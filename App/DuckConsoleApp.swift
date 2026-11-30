import SwiftUI

@main
struct DuckConsoleApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onChange(of: scenePhase) { phase in
                    // 离开前台时清除本端连续意图（与上游"页面关闭即释放网页输入"一致），并发 STOP。
                    if phase != .active { model.appWillResignActive() }
                }
        }
    }
}
