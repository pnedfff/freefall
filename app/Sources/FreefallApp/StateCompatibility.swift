import SwiftUI

// The macOS 27 Command Line Tools expose SwiftUI's @State macro but can
// omit its compiler plugin. Resolve the existing property wrapper instead.
typealias ViewState<Value> = SwiftUI.State<Value>
