import Foundation

@MainActor
final class V2ClientServices {
    private let api: V2APIClient
    let connectivity = V2ConnectivityMonitor()
    var onCreationBound: ((String, String) -> Void)?
    var onSelectPage: ((ChatShellSelection) -> Void)?
    var onConnectivityChange: ((V2NetworkStatus) -> Void)?
    let localStore: V2LocalStore
    let scope: V2ClientScope
    let streamCoordinator: V2StreamCoordinator
    let sessionRepository: V2SessionRepository
    let sessionPreparation: V2SessionPreparationService
    let account: V2AccountService
    let dashboard: V2DashboardService
    let dashboardRepository: V2DashboardRepository
    let sessionReads: V2SessionReadCoordinator
    let sessionDetail: V2SessionDetailService
    let sessionCreation: V2SessionCreationService
    let attachments: V2AttachmentService
    let attachmentInflight: V2AttachmentInflight
    let interactions: V2RuntimeInteractionService
    let devicePairing: V2DevicePairingService
    let agentSetup: AgentSetupCoordinator
    private var agentModels: [String: DeviceAgentModel] = [:]
    /// A freshly paired connector is asked for its agent model before the next
    /// dashboard snapshot lists it. Remembering when the model was created
    /// keeps the cleanup below from invalidating it in that observation window.
    private var agentModelCreatedAt: [String: Date] = [:]
    private let agentModelPairingGrace: TimeInterval = 30
    let deviceManagement: V2DeviceManagementService
    let modelProviders: V2ModelProviderService
    let workspaceFiles: V2WorkspaceFilesService
    let newSession: NewSessionModel

    init(api: V2APIClient, accountID: String) {
        self.api = api
        scope = V2ClientScope(serverURL: api.serverURL, accountID: accountID)
        let cacheDirectory = URL.applicationSupportDirectory.appendingPathComponent("AgentsAnywhere/Offline/v1")
            .appendingPathComponent(V2RestorationStore.scopeKey(scope))
        localStore = V2LocalStore(directory: cacheDirectory)
        sessionPreparation = V2SessionPreparationService(connectorAPI: api.connectors)
        account = V2AccountService(accountAPI: api.account)
        let streamCoordinator = V2StreamCoordinator(
            realtimeAPI: api.realtime,
            streamAPI: api.stream
        )
        self.streamCoordinator = streamCoordinator
        dashboard = V2DashboardService(
            connectorAPI: api.connectors,
            projectAPI: api.projects,
            sessionAPI: api.sessions,
            realtimeAPI: api.realtime,
            streamCoordinator: streamCoordinator
        )
        dashboardRepository = V2DashboardRepository(service: dashboard, localStore: localStore, scope: scope)
        sessionReads = V2SessionReadCoordinator { id in
            let response = try await api.sessions.markRead(sessionIds: [id])
            guard let receipt = response.sessions.first(where: { $0.id == id }) else { throw HTTPError.invalidResponse }
            return receipt
        }
        sessionDetail = V2SessionDetailService(
            sessionAPI: api.sessions,
            runtimeAPI: api.runtime,
            realtimeAPI: api.realtime,
            streamCoordinator: streamCoordinator
        )
        sessionCreation = V2SessionCreationService(sessionAPI: api.sessions)
        attachments = V2AttachmentService(attachmentAPI: api.attachments)
        attachmentInflight = V2AttachmentInflight()
        interactions = V2RuntimeInteractionService(runtimeAPI: api.runtime)
        let repository = V2SessionRepository(scope: scope, detail: sessionDetail, interactions: interactions, localStore: localStore)
        sessionRepository = repository
        // The first dashboard snapshot warms the most recent session caches so
        // opening one paints from memory. The repository caps and cancels it.
        streamCoordinator.prefetchSessions = { [weak repository] sessions in
            guard let repository else { return }
            repository.prefetchSessions(sessions)
        }
        devicePairing = V2DevicePairingService(connectorAPI: api.connectors)
        agentSetup = AgentSetupCoordinator(service: devicePairing)
        deviceManagement = V2DeviceManagementService(connectorAPI: api.connectors)
        modelProviders = V2ModelProviderService(providerAPI: api.modelProviders)
        workspaceFiles = V2WorkspaceFilesService(
            connectorAPI: api.connectors,
            serverURL: api.serverURL
        )
        newSession = NewSessionModel(scope: scope, devices: deviceManagement,
            preparation: sessionPreparation, creation: sessionCreation, projectAPI: api.projects)
        newSession.onProjectResolved = { [weak self] in self?.dashboardRepository.upsertProject($0) }
        newSession.onStaged = { [weak self] submission in
            guard let self else { return }
            sessionRepository.stageCreation(submission)
            dashboardRepository.upsert([submission.session])
            onSelectPage?(.session(submission.session.id))
            await flushCache()
        }
        newSession.onFailed = { [weak self] submission in
            var meta = submission.session; meta.status = .error
            self?.dashboardRepository.upsert([meta])
            self?.sessionRepository.localWorkDidChange(sessionID: meta.id)
        }
        newSession.onBound = { [weak self] submission, response in
            guard let self else { return }
            sessionRepository.bindCreation(submission, response: response)
            dashboardRepository.removeLocalSession(submission.session.id)
            dashboardRepository.upsert([response.session])
            onCreationBound?(submission.session.id, response.session.id)
        }
        sessionReads.updateConnectivity(.init(availability: .offline))
        connectivity.onChange = { [weak self] status in
            self?.streamCoordinator.updateConnectivity(status)
            self?.sessionRepository.updateConnectivity(status)
            self?.newSession.updateNetwork(status)
            self?.dashboardRepository.updateNetwork(status)
            self?.agentSetup.updateNetwork(status)
            self?.updateAgentConnections()
            // Only the real path state matters here. A dashboard that has not
            // refreshed yet is stale, not offline; feeding a synthetic offline
            // status froze receipts and made writers believe the server was
            // unreachable until the next snapshot.
            self?.sessionReads.updateConnectivity(status)
            self?.onConnectivityChange?(status)
        }
        connectivity.start()
    }

    func agents(on connectorID: String) -> DeviceAgentModel {
        if let model = agentModels[connectorID] { return model }
        let model = DeviceAgentModel(connectorID: connectorID, service: deviceManagement)
        agentModels[connectorID] = model
        agentModelCreatedAt[connectorID] = Date()
        updateAgentConnections()
        return model
    }

    func updateAgentConnections() {
        let connectors = dashboardRepository.connectors
        let online = Set(connectors.filter { $0.status == .online }.map(\.id))
        // A deleted connector must take its model with it: the map, each
        // model's inventory and its service reference otherwise live until
        // sign-out. Before the dashboard has loaded, however, an empty
        // connector list is "unknown", not "deleted" — and a model requested
        // right after pairing has not reached the next snapshot yet.
        let live = Set(connectors.map(\.id))
        if dashboardRepository.hasLoaded {
            let cutoff = Date().addingTimeInterval(-agentModelPairingGrace)
            for id in live { agentModelCreatedAt[id] = nil }
            for id in Array(agentModels.keys) where !live.contains(id) {
                if let created = agentModelCreatedAt[id], created > cutoff { continue }
                agentModels.removeValue(forKey: id)?.invalidate()
                agentModelCreatedAt[id] = nil
            }
        }
        for (id, model) in agentModels { model.updateConnection(dashboardRepository.isFresh && online.contains(id) && connectivity.status.availability != .offline) }
        if dashboardRepository.isFresh { agentSetup.updateConnectors(connectors) }
    }

    func editCreation(_ session: V2SessionModel, pending: V2PendingMessage) {
        guard let meta = session.metadata else { return }
        newSession.restoreCreationDraft(meta: meta, pending: pending)
        onSelectPage?(.newSession)
    }
    func discardCreation(_ id: String) {
        guard id.hasPrefix("local:") else { return }
        sessionRepository.remove(sessionIds: [id]); dashboardRepository.removeLocalSession(id)
        onSelectPage?(.newSession)
    }

    func restoreCache(selection: ChatShellSelection) async {
        await dashboardRepository.restoreCache()
        if case .session(let id) = selection { await sessionRepository.restoreCachedSession(id: id) }
    }

    func flushCache() async {
        newSession.saveDraft()
        await dashboardRepository.flushCache()
        await sessionRepository.flushCache()
    }

    func shutdown(removingCache: Bool = false) {
        onSelectPage = nil; onCreationBound = nil
        newSession.onStaged = nil; newSession.onBound = nil; newSession.onFailed = nil; newSession.onProjectResolved = nil
        Task { await localStore.close(removing: removingCache) }
        agentSetup.invalidate()
        agentModels.values.forEach { $0.invalidate() }; agentModels = [:]; agentModelCreatedAt = [:]
        streamCoordinator.invalidate()
        dashboardRepository.invalidate()
        sessionReads.invalidate()
        newSession.invalidate()
        connectivity.stop()
        onConnectivityChange = nil
        sessionRepository.reset()
        api.cancelOutstandingRequests()
    }
}
