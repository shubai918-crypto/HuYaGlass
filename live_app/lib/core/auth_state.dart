import 'package:get/get.dart';
import 'package:live_core/live_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 登录态单一响应式数据源
///
/// HuyaLoginManager 是单例，isLoggedIn 读内存 _cookie；
/// init() 有 _loaded 短路，登录后再调不会刷新 —— 必须走 setCookie()。
class AuthState extends GetxService {
  static AuthState get to => Get.find();

  final loggedIn = false.obs;
  final cookie = ''.obs;

  /// 与 HuyaLoginManager._key 保持一致
  static const String _key = 'huya_cookie';

  Worker? _versionWorker;

  @override
  void onInit() {
    super.onInit();
    final m = HuyaLoginManager();
    // manager 自带 RxInt 版本号：任何一处 setCookie/logout 都自动同步过来
    _versionWorker = ever<int>(m.instanceVersion, (_) => refresh());
    refresh();
  }

  @override
  void onClose() {
    _versionWorker?.dispose();
    super.onClose();
  }

  void refresh() {
    final m = HuyaLoginManager();
    loggedIn.value = m.isLoggedIn;
    cookie.value = m.cookie;
  }

  /// 保存 Cookie：唯一正确入口 setCookie（更新内存 + 落盘 + bump version）
  Future<bool> save(String raw) async {
    final c = raw.trim();
    if (c.isEmpty) return false;
    final m = HuyaLoginManager();
    m.setCookie(c);
    // setCookie 内部 _save() 是 fire-and-forget，这里补一次 await 确保落盘
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, c);
    } catch (_) {}
    loggedIn.value = m.isLoggedIn;
    cookie.value = m.cookie;
    return m.isLoggedIn;
  }

  /// 退出：logout() 是 void，不能 await
  Future<void> logout() async {
    HuyaLoginManager().logout();
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_key);
    } catch (_) {}
    loggedIn.value = false;
    cookie.value = '';
  }
}
