import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Stand-ins for what the app's files take from SwiftUI, so that the real Library compiles off the device.
protocol ObservableObject: AnyObject {}

@propertyWrapper
struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
