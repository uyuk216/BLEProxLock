public enum Role: String, Codable { case required, group, ignored }
public enum Presence { case near, away, unknown }
public enum PlaceMode: String, Codable { case suspended, normal, strict }
public enum Decision: Equatable { case lock, unlock, none }
public struct DeviceSnapshot {
    public let id: String
    public let role: Role
    public let presence: Presence

    public init(id: String, role: Role, presence: Presence) {
        self.id = id
        self.role = role
        self.presence = presence
    }
}
