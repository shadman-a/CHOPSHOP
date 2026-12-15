// Build: xcrun swiftc -parse-as-library Scripts/inspect_model.swift -o /tmp/chopshop-inspect
// Run: /tmp/chopshop-inspect /absolute/path/to/model.mlpackage
import CoreML
import Foundation

@main struct InspectModel {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            print("Usage: /tmp/chopshop-inspect /path/model.mlpackage")
            return
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let compiled = input.pathExtension == "mlmodelc" ? input : try await MLModel.compileModel(at: input)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: configuration)
        print(model.modelDescription)
        print("Compilation and CPU model loading passed. This does NOT validate separation quality, preprocessing, or memory on iPhone.")
    }
}
