import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

  /// 「文件 App / 其他 App 分享 → 用栖弦打开」时走这里。
  /// AppDelegate 的 application(_:open:options:) 是另一条老式路径，两处都接上，
  /// 避免不同系统版本走不同回调导致漏接。
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    for context in URLContexts {
      let url = context.url
      if url.isFileURL {
        CyShineIncomingAudio.shared.accept(url: url)
      }
    }
    super.scene(scene, openURLContexts: URLContexts)
  }
}
