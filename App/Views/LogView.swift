import SwiftUI

struct LogView: View {
    @EnvironmentObject var model: AppModel
    private let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        List(model.logs.reversed()) { e in
            VStack(alignment: .leading, spacing: 2) {
                Text(df.string(from: e.at)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                Text(e.text).font(.footnote).textSelection(.enabled)
            }
        }
        .navigationTitle("系统日志")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareLink(item: model.exportLog(), preview: SharePreview("microduck-ios.log")) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
    }
}
