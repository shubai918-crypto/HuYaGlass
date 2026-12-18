import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:live_core/live_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Identity {
  _Identity({this.nick = '', this.avatar = '', this.level = '', this.uid = ''});
  final String nick;
  final String avatar;
  final String level;
  final String uid;
  bool get useful => nick.isNotEmpty || avatar.isNotEmpty;
}

/// 登录用户真实资料（昵称 / 头像 / UID / 等级）
///
/// 身份来源：HuyaLoginManager 的 Cookie。
/// - UID 直接从 Cookie 的 udb_uid / yyuid 解析，登录瞬间即可显示；
/// - 昵称 / 头像 / 等级 带 Cookie 请求虎牙个人中心与主页解析，成功后本地持久化，
///   下次启动立即显示真实资料，不再出现「虎牙用户」占位符。
class UserProfile extends GetxService {
  static UserProfile get to => Get.find();

  final logged = false.obs;
  final nickname = ''.obs;
  final avatar = ''.obs;
  final uid = ''.obs;
  final level = ''.obs;

  final loading = false.obs;
  final error = ''.obs;
  final updatedAt = 0.obs;

  static const _kNick = 'up_nick';
  static const _kAvatar = 'up_avatar';
  static const _kUid = 'up_uid';
  static const _kLevel = 'up_level';
  static const _kTs = 'up_ts';

  Worker? _versionWorker;
  bool _fetching = false;
  bool _restored = false;

  static final List<RegExp> _nickRes = [
    RegExp(r'"nick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"sNick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"nickName"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"sNickname"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"nickname"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"uNick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"userName"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"username"\s*:\s*"([^"]{1,40})"'),
  ];

  static final List<RegExp> _avatarRes = [
    RegExp(r'"avatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"sAvatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatarUrl"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatar_180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatar"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"sAvatar"\s*:\s*"([^"]{4,300})"'),
  ];

  static final RegExp _avatarUrlRe =
      RegExp(r'https?://[a-zA-Z0-9.\-]*msstatic\.com/avatar/[^"\s<>\\]+');

  static final RegExp _levelRe =
      RegExp(r'"(?:level|iLevel|userLevel|uLevel|grade)"\s*:\s*"?(\d{1,3})"?');

  static const Set<String> _badNicks = {
    'null', 'undefined', 'false', 'true', '0', '虎牙直播', 'huya', 'HUYA',
  };

  @override
  void onInit() {
    super.onInit();
    _restore();
    final m = HuyaLoginManager();
    _versionWorker = ever<int>(m.instanceVersion, (_) => _syncFromManager());
    _syncFromManager();
  }

  @override
  void onClose() {
    _versionWorker?.dispose();
    super.onClose();
  }

  Future<void> _restore() async {
    try {
      final p = await SharedPreferences.getInstance();
      nickname.value = p.getString(_kNick) ?? '';
      avatar.value = p.getString(_kAvatar) ?? '';
      uid.value = p.getString(_kUid) ?? '';
      level.value = p.getString(_kLevel) ?? '';
      updatedAt.value = p.getInt(_kTs) ?? 0;
    } catch (_) {}
    _restored = true;
    _syncFromManager();
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_kNick, nickname.value);
      await p.setString(_kAvatar, avatar.value);
      await p.setString(_kUid, uid.value);
      await p.setString(_kLevel, level.value);
      await p.setInt(_kTs, updatedAt.value);
    } catch (_) {}
  }

  void _syncFromManager() {
    final m = HuyaLoginManager();
    final loggedIn = m.isLoggedIn;
    logged.value = loggedIn;
    if (!loggedIn) {
      nickname.value = '';
      avatar.value = '';
      uid.value = '';
      level.value = '';
      error.value = '';
      updatedAt.value = 0;
      return;
    }
    final id = _uidFromCookie(m.cookie);
    if (id.isNotEmpty) uid.value = id;
    if (!_restored) return;
    if (nickname.isEmpty || avatar.isEmpty) ensureLoaded();
  }

  /// 已登录但资料缺失时自动补齐（不重复请求）
  void ensureLoaded() {
    if (!logged.value || _fetching) return;
    if (nickname.isNotEmpty && avatar.isNotEmpty) return;
    refresh();
  }

  String _uidFromCookie(String cookie) {
    for (final k in const ['udb_uid', 'yyuid', 'uid']) {
      final m = RegExp('(?:^|;\\s*)$k=([^;]+)').firstMatch(cookie);
      if (m != null) {
        final v = m.group(1)!.trim();
        if (v.isNotEmpty && v != '0') return v;
      }
    }
    return '';
  }

  /// 强制重新拉取真实资料
  Future<void> refresh() async {
    if (_fetching) return;
    final m = HuyaLoginManager();
    if (!m.isLoggedIn) {
      error.value = '未登录';
      return;
    }
    _fetching = true;
    loading.value = true;
    error.value = '';

    final cookie = m.cookie;
    final id = _uidFromCookie(cookie);
    if (id.isNotEmpty) uid.value = id;

    try {
      final got = await _resolve(id, cookie);
      if (got != null && got.useful) {
        if (got.nick.isNotEmpty) nickname.value = got.nick;
        if (got.avatar.isNotEmpty) avatar.value = got.avatar;
        if (got.level.isNotEmpty) level.value = got.level;
        if (got.uid.isNotEmpty) uid.value = got.uid;
        updatedAt.value = DateTime.now().millisecondsSinceEpoch;
        await _persist();
        if (nickname.isEmpty || avatar.isEmpty) {
          error.value = '资料不完整，点击重试';
        }
      } else {
        error.value = '未能读取资料，点击重试';
      }
    } catch (_) {
      error.value = '网络异常，点击重试';
    } finally {
      _fetching = false;
      loading.value = false;
    }
  }

  Future<_Identity?> _resolve(String uid, String cookie) async {
    // 个人中心是「当前登录用户」自己的页面，可全局解析
    final scoped = <String>[
      'https://i.huya.com/',
      'https://i.huya.com/index.php',
    ];
    for (final u in scoped) {
      final body = await _get(u, cookie);
      final id = _parse(body, uid, allowGlobal: true);
      if (id != null && id.useful) return id;
    }

    // 主页含大量推荐主播，只信任「UID 邻域」内的字段，避免取到别人昵称
    final home = await _get('https://www.huya.com/', cookie);
    final near = _parse(home, uid, allowGlobal: false);
    if (near != null && near.useful) return near;

    // 若该 UID 本身是主播，其空间页也是本人资料
    if (uid.isNotEmpty) {
      for (final u in ['https://www.huya.com/$uid', 'https://www.huya.com/u/$uid']) {
        final body = await _get(u, cookie);
        final id = _parse(body, uid, allowGlobal: true);
        if (id != null && id.useful) return id;
      }
    }
    return null;
  }

  Future<String> _get(String url, String cookie) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 7));
      req.headers.set('User-Agent',
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
      req.headers.set('Referer', 'https://www.huya.com/');
      req.headers.set('Accept', 'text/html,application/json;q=0.9,*/*;q=0.8');
      req.headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
      req.headers.set('Cookie', cookie);
      req.followRedirects = true;
      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return '';
      return await resp
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      return '';
    } finally {
      client.close(force: true);
    }
  }

  _Identity? _parse(String raw, String uid, {required bool allowGlobal}) {
    if (raw.isEmpty) return null;
    final body = raw.replaceAll(r'\/', '/');

    String scope = body;
    bool scoped = false;
    if (uid.isNotEmpty) {
      final at = body.indexOf(uid);
      if (at >= 0) {
        final start = (at - 700).clamp(0, body.length);
        final end = (at + 700).clamp(0, body.length);
        scope = body.substring(start, end);
        scoped = true;
      }
    }

    _Identity? read(String text) {
      String nick = '';
      for (final re in _nickRes) {
        final m = re.firstMatch(text);
        if (m != null) {
          final v = _decode(m.group(1)!);
          if (v.isNotEmpty && !_badNicks.contains(v) && !v.contains('<') && !v.contains('{')) {
            nick = v;
            break;
          }
        }
      }
      String av = '';
      for (final re in _avatarRes) {
        final m = re.firstMatch(text);
        if (m != null) {
          final v = _decode(m.group(1)!);
          if (v.startsWith('http')) { av = v; break; }
        }
      }
      if (av.isEmpty) {
        final m = _avatarUrlRe.firstMatch(text);
        if (m != null) av = m.group(0)!;
      }
      String lv = '';
      final lm = _levelRe.firstMatch(text);
      if (lm != null) lv = lm.group(1)!;
      if (nick.isEmpty && av.isEmpty) return null;
      return _Identity(nick: nick, avatar: av, level: lv, uid: uid);
    }

    // 先用 UID 邻域（最可信）
    if (scoped) {
      final near = read(scope);
      if (near != null && near.nick.isNotEmpty) return near;
    }
    if (!allowGlobal) return null;
    return read(body);
  }

  String _decode(String s) {
    var out = s.replaceAll(r'\/', '/');
    out = out.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    return out.trim();
  }

  /// 退出登录：清空内存 + 本地缓存
  Future<void> clear() async {
    nickname.value = '';
    avatar.value = '';
    uid.value = '';
    level.value = '';
    error.value = '';
    updatedAt.value = 0;
    logged.value = false;
    try {
      final p = await SharedPreferences.getInstance();
      for (final k in const [_kNick, _kAvatar, _kUid, _kLevel, _kTs]) {
        await p.remove(k);
      }
    } catch (_) {}
  }
}
