// iOS 27 启动期「剪贴板死锁」兜底（可随时整体删掉，不影响任何功能）。
//
// 现象（用户报「打不开 / 卡在启动图」）：
//   全新签名的包启动约 2 秒后画面冻结在启动页，系统「无响应」报告
//   （bug_type 309，0x8BADF00D）里主线程停在
//       Flutter → +[_UIConcretePasteboard _pasteboardNamed:...]
//              → [UIPasteboard generalPasteboard].hasStrings
//   10 秒后被看门狗 SIGKILL。
//
// 触发链（已对着 Flutter 3.47.7 源码核实）：
//   首页搜索框是 TextField → EditableText.initState 里
//   `clipboardStatus.addListener(_onChangedClipboardStatus)`；
//   ClipboardStatusNotifier.addListener 发现 value 还是 unknown，立刻 update()
//   → Clipboard.hasStrings() → 引擎在主线程同步问系统剪贴板。
//   iOS 27 对「从未授权过粘贴」的 App，处理这条剪贴板连接时要走授权流程，
//   而启动那一瞬间（场景还没稳定）弹窗出不来，同步 XPC 永不返回 ——
//   主线程被钉死，界面就停在启动页。
//   旧包（同一台机器上 2.0.12）不炸，是因为那个 bundle id 早就有授权记录。
//
// 处理：启动后的头 15 秒，把 `+[UIPasteboard generalPasteboard]` 的返回值改成 nil。
//   引擎拿到 nil 只会把「当前能不能粘贴」判成否（启动阶段我们本来也不需要粘贴），
//   不会崩；等窗口结束、用户真正长按输入框时，那次读取会正常弹出系统
//   「允许粘贴」，授权一次之后就不再卡。
//
// 为什么用替换 IMP 而不是 swizzle 方法：只换实现、不动选择器名，
//   窗口结束后按原 IMP 还原，对系统与 Flutter 都无侵入。

import Foundation
import UIKit

final class PasteboardLaunchGuard {

  private static let lock = NSLock()
  private static var deadline: CFAbsoluteTime = 0
  private static var installed = false
  private static var stubbedCount = 0
  private static var method: Method?
  private static var originalIMP: IMP?

  /// 在 didFinishLaunching 里调用。window 是拦截窗口（秒）。
  static func install(window: TimeInterval = 15) {
    lock.lock()
    if installed {
      lock.unlock()
      return
    }
    installed = true
    deadline = CFAbsoluteTimeGetCurrent() + window
    lock.unlock()

    // 类方法在元类里就是实例方法，所以取元类。
    guard let meta = object_getClass(UIPasteboard.self) else { return }
    let selector = NSSelectorFromString("generalPasteboard")
    guard let m = class_getInstanceMethod(meta, selector) else { return }
    let original = method_getImplementation(m)

    typealias GeneralFn = @convention(c) (AnyObject, Selector) -> AnyObject?
    let callOriginal: GeneralFn = unsafeBitCast(original, to: GeneralFn.self)

    let block: @convention(block) (AnyObject) -> AnyObject? = { receiver in
      if PasteboardLaunchGuard.isGuarding {
        PasteboardLaunchGuard.noteStubbed()
        return nil
      }
      return callOriginal(receiver, selector)
    }

    method_setImplementation(m, imp_implementationWithBlock(block))
    method = m
    originalIMP = original

    // 窗口结束后还原，并把结果写进 App 内日志，方便下次真机排查。
    DispatchQueue.main.asyncAfter(deadline: .now() + window + 0.2) {
      PasteboardLaunchGuard.restore()
      PasteboardLaunchGuard.report()
    }
  }

  private static var isGuarding: Bool {
    lock.lock()
    defer { lock.unlock() }
    return installed && originalIMP != nil && CFAbsoluteTimeGetCurrent() < deadline
  }

  private static func noteStubbed() {
    lock.lock()
    stubbedCount += 1
    lock.unlock()
  }

  private static func restore() {
    lock.lock()
    let m = method
    let imp = originalIMP
    method = nil
    originalIMP = nil
    lock.unlock()
    if let m, let imp {
      method_setImplementation(m, imp)
    }
  }

  private static func report() {
    lock.lock()
    let count = stubbedCount
    lock.unlock()
    if count > 0 {
      CyShineNativeLog.write(
        "pasteboard",
        "启动期拦截了 \(count) 次剪贴板访问（iOS 27 授权未就绪时会死锁，已按 nil 放行）"
      )
    }
  }
}
