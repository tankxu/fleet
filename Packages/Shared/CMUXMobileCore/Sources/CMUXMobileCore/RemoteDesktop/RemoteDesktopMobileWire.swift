import Foundation

/// The names and JSON coding of the remote desktop mobile RPC, shared by Mac and phone.
///
/// The phone controls a Mac desktop in two planes:
/// - Control (this RPC, over the paired connection): list the desktops, start
///   and stop a stream, send input, ask for a keyframe.
/// - Video (a UDP channel described by ``RemoteDesktopDatagram``): H.264 access
///   units, split into encrypted datagrams. When the UDP channel cannot be
///   opened, the Mac pushes the same access units as ``frameTopic`` events
///   instead, and the phone acks each one with ``frameAckMethod``.
///
/// Methods:
/// - `mobile.remote_desktop.list` returns a ``RemoteDesktopMobileList``.
/// - `mobile.remote_desktop.start` ``RemoteDesktopStartRequest`` returns a ``RemoteDesktopStartReply``.
/// - `mobile.remote_desktop.stop` `{session_id}` ends a stream (and removes a virtual display it created).
/// - `mobile.remote_desktop.input` `{session_id, events}` injects ``RemoteDesktopInputEvent`` values in order.
/// - `mobile.remote_desktop.keyframe` `{session_id}` asks the encoder for a keyframe.
/// - `mobile.remote_desktop.use_events` `{session_id}` switches video to RPC events (UDP did not connect).
/// - `mobile.remote_desktop.frame_ack` `{session_id, frame}` acks an event-carried frame.
public struct RemoteDesktopMobileWire: Sendable {
    /// The host capability that advertises remote desktop.
    public static let capability = "remote_desktop.v1"
    /// Lists the Mac's desktops.
    public static let listMethod = "mobile.remote_desktop.list"
    /// Starts a stream.
    public static let startMethod = "mobile.remote_desktop.start"
    /// Stops a stream.
    public static let stopMethod = "mobile.remote_desktop.stop"
    /// Injects input.
    public static let inputMethod = "mobile.remote_desktop.input"
    /// Requests a keyframe.
    public static let keyframeMethod = "mobile.remote_desktop.keyframe"
    /// Moves video onto RPC events.
    public static let useEventsMethod = "mobile.remote_desktop.use_events"
    /// Acks one event-carried frame.
    public static let frameAckMethod = "mobile.remote_desktop.frame_ack"
    /// The event topic carrying ``RemoteDesktopFrameEvent`` payloads (RPC fallback).
    public static let frameTopic = "remote_desktop.frame"
    /// The event topic carrying ``RemoteDesktopStateEvent`` payloads.
    public static let stateTopic = "remote_desktop.state"

    /// Every method, for the host's method inventory.
    public static let methods = [
        listMethod, startMethod, stopMethod, inputMethod, keyframeMethod, useEventsMethod, frameAckMethod,
    ]

    /// Creates the coder.
    public init() {}

    /// Encodes a wire value into a JSON object for a `JSONSerialization`-based payload.
    public func jsonObject<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    /// Decodes a wire value from JSON bytes.
    public func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }

    /// Decodes a wire value from a `JSONSerialization` object (RPC params).
    public func decode<Value: Decodable>(_ type: Value.Type, fromObject object: Any) throws -> Value {
        try decode(type, from: JSONSerialization.data(withJSONObject: object))
    }
}
