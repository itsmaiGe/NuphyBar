import Foundation

public enum ResearchPilotActivity: Sendable {
    case working, waiting, idle, failed, unavailable
}

public struct ResearchPilotSnapshot: Sendable {
    public let scope: String
    public let activities: [String: ResearchPilotActivity]
    public let owner: AgentProcessOwner?
    public let enabled: Bool
    public let announceEndings: Bool

    public init(scope: String, activities: [String: ResearchPilotActivity],
        owner: AgentProcessOwner? = nil, enabled: Bool = true, announceEndings: Bool = true) {
        self.scope = scope
        self.activities = activities
        self.owner = owner
        self.enabled = enabled
        self.announceEndings = announceEndings
    }
}

public protocol ResearchPilotReading: Sendable {
    func snapshot() async -> ResearchPilotSnapshot?
}

public actor ResearchPilotClient: ResearchPilotReading {
    private let home: URL
    private let fetch: @Sendable (URLRequest) async throws -> Data
    private var hasObservation = false

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fetch: (@Sendable (URLRequest) async throws -> Data)? = nil) {
        self.home = home
        self.fetch = fetch ?? Self.load
    }

    public func snapshot() async -> ResearchPilotSnapshot? {
        guard IntegrationInstaller(homeURL: home, helperPath: "").isInstalled(.researchPilot) else {
            return ResearchPilotSnapshot(scope: "", activities: [:], enabled: false)
        }
        do {
            let directory = home.appending(path: ".pipilot")
            let connectionURL = directory.appending(path: "local-connection.json")
            let controlURL = directory.appending(path: "host-control.json")
            let connectionData = try Self.descriptor(connectionURL)
            let controlData = try Self.descriptor(controlURL)
            let connection = try JSONDecoder().decode(Connection.self, from: connectionData)
            let control = try JSONDecoder().decode(Control.self, from: controlData)
            guard connection.version == 1, (1...65535).contains(connection.port),
                  connection.token.count == 64, connection.token.allSatisfy(\.isHexDigit),
                  let owner = AgentProcessOwner.owner(of: control.pid), owner.status() == .alive else { return nil }
            let base = URL(string: "http://127.0.0.1:\(connection.port)")!
            var request = URLRequest(url: base.appending(path: "instance/v1/identity"))
            request.timeoutInterval = 2
            request.setValue(connection.token, forHTTPHeaderField: "x-pipilot-instance-token")
            let identity = try JSONDecoder().decode(Identity.self, from: await fetch(request))
            guard let binding = identity.binding, identity.instanceId == connection.instanceId,
                  identity.appEpoch == connection.appEpoch else { return nil }
            var agentsRequest = request
            agentsRequest.url = base.appending(path: "instance/v1/mobile/api/agents")
            agentsRequest.setValue(try JSONEncoder().encode(binding).base64EncodedString(),
                forHTTPHeaderField: "x-pipilot-binding")
            let agents = try JSONDecoder().decode(Agents.self, from: await fetch(agentsRequest))
            let after = try JSONDecoder().decode(Identity.self, from: await fetch(request))
            guard after.binding == binding,
                  try Self.descriptor(connectionURL) == connectionData,
                  try Self.descriptor(controlURL) == controlData,
                  owner.status() == .alive else { return nil }
            guard IntegrationInstaller(homeURL: home, helperPath: "").isInstalled(.researchPilot) else {
                return ResearchPilotSnapshot(scope: "", activities: [:], enabled: false)
            }
            var activities: [String: ResearchPilotActivity] = [:]
            for agent in agents.agents where agent.agent == "pi" {
                guard let id = agent.sessionId, UUID(uuidString: id) != nil,
                      activities[id] == nil else { return nil }
                if agent.dormant == true { continue }
                if agent.starting == true {
                    activities[id] = .unavailable
                } else if !(agent.error ?? "").isEmpty {
                    activities[id] = .failed
                } else if agent.running == false {
                    continue
                } else {
                    guard agent.running == true, let busy = agent.busy else { return nil }
                    if agent.approval != nil {
                        activities[id] = .waiting
                    } else if busy || agent.compacting != nil {
                        activities[id] = .working
                    } else {
                        activities[id] = .idle
                    }
                }
            }
            let snapshot = ResearchPilotSnapshot(scope: binding.instanceId + ":" + binding.appEpoch,
                activities: activities, owner: owner, announceEndings: hasObservation)
            hasObservation = true
            return snapshot
        } catch {
            return nil
        }
    }

    private static func descriptor(_ url: URL) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 64 * 1024 else { throw ClientError.invalidResponse }
        return try Data(contentsOf: url)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 3
        return URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    private static func load(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              data.count <= 4 * 1024 * 1024 else { throw ClientError.invalidResponse }
        return data
    }

    private enum ClientError: Error { case invalidResponse }

    private struct Connection: Decodable {
        let version: Int
        let instanceId: String
        let appEpoch: String
        let port: Int
        let token: String
    }

    private struct Control: Decodable {
        let pid: Int32
    }

    private struct Identity: Decodable {
        let protocolVersion: Int
        let daemonProtocol: Int
        let instanceId: String
        let appEpoch: String
        let components: [Component]
        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol"
            case daemonProtocol, instanceId, appEpoch, components
        }
        var binding: Binding? {
            let daemons = components.filter { $0.name == "daemon" }
            guard protocolVersion == 2, daemonProtocol == 2, !instanceId.isEmpty,
                  !appEpoch.isEmpty, appEpoch != "unknown",
                  daemons.count == 1, let epoch = daemons.first?.epoch,
                  !epoch.isEmpty, epoch != "unknown" else { return nil }
            return Binding(protocolVersion: 2, instanceId: instanceId, appEpoch: appEpoch, daemonEpoch: epoch)
        }
    }

    private struct Component: Decodable {
        let name: String
        let epoch: String?
    }
    private struct Binding: Codable, Equatable {
        let protocolVersion: Int
        let instanceId: String
        let appEpoch: String
        let daemonEpoch: String
        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol"
            case instanceId, appEpoch, daemonEpoch
        }
    }

    private struct Agents: Decodable { let agents: [Agent] }
    private struct Agent: Decodable {
        let agent: String
        let sessionId: String?
        let running: Bool?
        let starting: Bool?
        let dormant: Bool?
        let busy: Bool?
        let error: String?
        let approval: Metadata?
        let compacting: Metadata?
    }
    private struct Metadata: Decodable {}
}

private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
