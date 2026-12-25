import Foundation

/// Signs the system has none of, drawn as SF Symbols so they change by the
/// system's own transitions.
public enum Symbols {
    /// Six dots in two columns, the handle a row is dragged by.
    public static let drag = "drag.dots"
    /// The packed app keeps the resources in its `Resources`; `module` is for
    /// tests and a bare build.
    public static let bundle = Bundle.main.url(forResource: "Cherry_CherryUI", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? .module
}
