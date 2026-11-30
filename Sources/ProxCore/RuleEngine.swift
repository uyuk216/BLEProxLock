public func decide(devices: [DeviceSnapshot], placeMode: PlaceMode, isLocked: Bool) -> Decision {
    guard placeMode != .suspended else { return .none }

    let activeDevices = devices.filter { $0.role != .ignored }
    guard !activeDevices.isEmpty else { return .none }

    let requiredDevices = activeDevices.filter { $0.role == .required }
    let groupDevices = activeDevices.filter { $0.role == .group }

    if isLocked {
        let allRequiredNear = requiredDevices.allSatisfy { $0.presence == .near }
        let noGroupDevices = groupDevices.isEmpty
        let anyGroupNear = groupDevices.contains { $0.presence == .near }
        return allRequiredNear && (noGroupDevices || anyGroupNear) ? .unlock : .none
    }

    if requiredDevices.contains(where: { $0.presence == .away }) {
        return .lock
    }

    // A required device still in its observation grace period must be resolved
    // before a group-only absence can lock the screen.
    guard !requiredDevices.contains(where: { $0.presence == .unknown }) else { return .none }

    let allGroupsAway = !groupDevices.isEmpty && groupDevices.allSatisfy { $0.presence == .away }
    if allGroupsAway {
        return .lock
    }

    return .none
}
