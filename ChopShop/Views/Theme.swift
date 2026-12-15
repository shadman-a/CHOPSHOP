import SwiftUI

enum ShopTheme {
    static let background = Color(red: 0.055, green: 0.058, blue: 0.07)
    static let panel = Color(red: 0.10, green: 0.105, blue: 0.125)
    static let purple = Color(red: 0.67, green: 0.48, blue: 1)
    static let colors: [Color] = [.init(red: 0.67, green: 0.48, blue: 1), .cyan, .orange, .pink, .mint, .yellow, .indigo, .teal]
}
extension View {
    func shopPanel() -> some View {
        padding(16).background(ShopTheme.panel, in: RoundedRectangle(cornerRadius: 16))
    }
}
struct SectionTitle: View {
    var title: String
    var subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(.headline, design: .monospaced)).tracking(2)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
