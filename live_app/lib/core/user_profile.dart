import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:live_core/live_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'huya_wup.dart';

class _Src {
  _Src(this.label, this.url, this.global);
  final String label;
  final String url;
  final bool global;
}

class _Parsed {
  String nick = '';
  String avatar = '';
  String level = '';
}

/// 登录用户真实资料：昵称 / 头像 / UID / 等级 / 虎牙号
///
/// 取数顺序：
///   1. UID / guid 直接从 Cookie 解析（登录瞬间可见）；
///   2. **WUP 官方接口** webLiveUI.getWebUserBaseInfo → 真实昵称 + 头像 + 虎牙号；
///      wupu.getUserLevelPrivilegePage → 等级；
///   3. WUP 不可用时退回 HTML 多源合并（个人中心 / 首页 / 空间页）；
///   4. 全部失败可手动补全并持久化，页面永不退回占位符。
class UserProfile extends GetxService {
  static UserProfile get to => Get.find();

  final logged = false.obs;
  final nickname = ''.obs;
  final avatar = ''.obs;
  final uid = ''.obs;
  final level = ''.obs;
  final hyId = ''.obs;

  final loading = false.obs;
  final error = ''.obs;
  final updatedAt = 0.obs;
  final diag = ''.obs;

  final nickManual = false.obs;
  final levelManual = false.obs;

  static const _kNick = 'up_nick';
  static const _kAvatar = 'up_avatar';
  static const _kUid = 'up_uid';
  static const _kLevel = 'up_level';
  static const _kHyId = 'up_hyid';
  static const _kTs = 'up_ts';
  static const _kNickManual = 'up_nick_manual';
  static const _kLevelManual = 'up_level_manual';

  Worker? _versionWorker;
  bool _fetching = false;
  bool _restored = false;

  static final List<RegExp> _nickJson = [
    RegExp(r'"nick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"sNick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"nickName"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"sNickname"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"nickname"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"uNick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"yyNick"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"userName"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'"username"\s*:\s*"([^"]{1,40})"'),
    RegExp(r"'nick'\s*:\s*'([^']{1,40})'"),
    RegExp(r"'sNick'\s*:\s*'([^']{1,40})'"),
  ];

  static final List<RegExp> _nickContext = [
    RegExp(r'"name"\s*:\s*"([^"]{1,40})"'),
    RegExp(r'class="nick"[^>]*>\s*([^<]{1,40})\s*<'),
    RegExp(r'class="nickname"[^>]*>\s*([^<]{1,40})\s*<'),
    RegExp(r'class="user-name"[^>]*>\s*([^<]{1,40})\s*<'),
    RegExp(r'class="username"[^>]*>\s*([^<]{1,40})\s*<'),
    RegExp(r'class="user-nick"[^>]*>\s*([^<]{1,40})\s*<'),
    RegExp(r'alt="([^"]{1,40})"[^>]*class="[^"]*avatar'),
  ];

  static final List<RegExp> _avatarJson = [
    RegExp(r'"avatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"sAvatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatarUrl"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatar"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"sAvatar"\s*:\s*"([^"]{4,300})"'),
  ];

  static final RegExp _avatarUrlRe =
      RegExp(r'https?://[a-zA-Z0-9.\-]*msstatic\.com/avatar/[^"\s<>\\)]+');
  static final RegExp _avatarSrcRe =
      RegExp(r'src="([^"]*msstatic\.com/avatar/[^"]+)"');
  static final RegExp _hyIdRe = RegExp(r'hy_\d{6,}');

  static final List<RegExp> _levelRes = [
    RegExp(r'"(?:level|iLevel|userLevel|uLevel|grade|userGrade)"\s*:\s*"?(\d{1,3})"?'),
    RegExp(r'class="[^"]*level[^"]*"[^>]*>\s*(?:Lv\.?\s*)?(\d{1,3})'),
    RegExp(r'Lv\.?\s*(\d{1,3})'),
    RegExp(r'等级[^\d]{0,8}(\d{1,3})'),
  ];

  static const Set<String> _badNicks = {
    'null', 'undefined', 'false', 'true', '0', '虎牙', '虎牙直播', 'huya', 'HUYA',
    '登录', '注册', '首页', '下载', '开播', '我的', '个人中心', '设置', '退出',
    '游客', '匿名', '昵称', '用户名', '主播', '直播间', '更多', '全部', '推荐',
    '关注', '订阅', '历史', '搜索', '消息', '通知', '客服', '帮助',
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
      hyId.value = p.getString(_kHyId) ?? '';
      updatedAt.value = p.getInt(_kTs) ?? 0;
      nickManual.value = p.getBool(_kNickManual) ?? false;
      levelManual.value = p.getBool(_kLevelManual) ?? false;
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
      await p.setString(_kHyId, hyId.value);
      await p.setInt(_kTs, updatedAt.value);
      await p.setBool(_kNickManual, nickManual.value);
      await p.setBool(_kLevelManual, levelManual.value);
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
      hyId.value = '';
      error.value = '';
      updatedAt.value = 0;
      nickManual.value = false;
      levelManual.value = false;
      return;
    }
    final id = HuyaWup.uidFrom(m.cookie);
    if (id > 0) uid.value = '$id';
    if (!_restored) return;
    if (nickname.isEmpty || avatar.isEmpty || level.isEmpty) ensureLoaded();
  }

  void ensureLoaded() {
    if (!logged.value || _fetching) return;
    if (nickname.isNotEmpty && avatar.isNotEmpty && level.isNotEmpty) return;
    refresh();
  }

  List<_Src> _htmlSources(String id) => [
        _Src('个人中心', 'https://i.huya.com/', true),
        _Src('虎牙首页', 'https://www.huya.com/', false),
        if (id.isNotEmpty) _Src('空间页', 'https://www.huya.com/$id', true),
      ];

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
    final id = HuyaWup.uidFrom(cookie);
    if (id > 0) uid.value = '$id';

    final log = <String>[];
    String nick = nickManual.value ? nickname.value : '';
    String av = avatar.value;
    String lv = levelManual.value ? level.value : '';

    try {
      // ① 官方 WUP 接口
      final base = await HuyaProfileApi.baseInfo(cookie);
      log.add(base.diag);
      if (nick.isEmpty && base.nick.isNotEmpty) nick = base.nick;
      if (av.isEmpty && base.avatar.isNotEmpty) av = base.avatar;
      if (base.hyId.isNotEmpty) hyId.value = base.hyId;

      if (lv.isEmpty) {
        final (l, d) = await HuyaProfileApi.level(cookie);
        log.add(d);
        if (l.isNotEmpty) lv = l;
      }

      // ② HTML 兜底（只补还缺的字段）
      if (nick.isEmpty || av.isEmpty || lv.isEmpty) {
        for (final s in _htmlSources('$id')) {
          if (nick.isNotEmpty && av.isNotEmpty && lv.isNotEmpty) break;
          final body = await _get(s.url, cookie);
          if (body.isEmpty) {
            log.add('✗ ${s.label} — 无响应');
            continue;
          }
          final got = _parse(body, '$id', global: s.global);
          final hits = <String>[];
          if (nick.isEmpty && got.nick.isNotEmpty) { nick = got.nick; hits.add('昵称'); }
          if (av.isEmpty && got.avatar.isNotEmpty) { av = got.avatar; hits.add('头像'); }
          if (lv.isEmpty && got.level.isNotEmpty) { lv = got.level; hits.add('等级'); }
          log.add(hits.isEmpty
              ? '· ${s.label} — ${body.length} 字节，无新字段'
              : '✓ ${s.label} — 命中 ${hits.join("/")}');
        }
      }

      if (nick.isNotEmpty && !nickManual.value) nickname.value = nick;
      if (av.isNotEmpty) avatar.value = av;
      if (lv.isNotEmpty && !levelManual.value) level.value = lv;
      if (nickname.isNotEmpty || avatar.isNotEmpty) {
        updatedAt.value = DateTime.now().millisecondsSinceEpoch;
      }
      await _persist();

      final missing = <String>[
        if (nickname.isEmpty) '昵称',
        if (avatar.isEmpty) '头像',
        if (level.isEmpty) '等级',
      ];
      error.value = missing.isEmpty ? '' : '未获取到${missing.join("、")}，可重试或手动补全';
      diag.value = log.join('\n');
    } catch (e) {
      error.value = '网络异常，可重试或手动补全';
      diag.value = '${log.join("\n")}\n! 异常：$e';
    } finally {
      _fetching = false;
      loading.value = false;
    }
  }

  Future<void> setNickname(String v) async {
    final t = v.trim();
    if (t.isEmpty) return;
    nickname.value = t;
    nickManual.value = true;
    updatedAt.value = DateTime.now().millisecondsSinceEpoch;
    error.value = avatar.isEmpty ? '未获取到头像，可重试' : '';
    await _persist();
  }

  Future<void> setLevel(String v) async {
    final t = v.trim().replaceAll(RegExp(r'[^0-9]'), '');
    if (t.isEmpty) return;
    level.value = t;
    levelManual.value = true;
    updatedAt.value = DateTime.now().millisecondsSinceEpoch;
    await _persist();
  }

  Future<void> clearManual() async {
    nickManual.value = false;
    levelManual.value = false;
    await _persist();
    await refresh();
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
          .timeout(const Duration(seconds: 9));
    } catch (_) {
      return '';
    } finally {
      client.close(force: true);
    }
  }

  String _win(String body, int at, int radius) {
    final s = (at - radius).clamp(0, body.length);
    final e = (at + radius).clamp(0, body.length);
    return body.substring(s, e);
  }

  _Parsed _parse(String raw, String uid, {required bool global}) {
    final out = _Parsed();
    if (raw.isEmpty) return out;
    final body = _unescapeHtml(raw.replaceAll(r'\/', '/'));

    final windows = <String>[];
    if (uid.isNotEmpty) {
      for (final m in RegExp(uid).allMatches(body).take(4)) {
        windows.add(_win(body, m.start, 1600));
      }
    }
    final avHit = _avatarUrlRe.firstMatch(body) ?? _avatarSrcRe.firstMatch(body);
    if (avHit != null) windows.add(_win(body, avHit.start, 1400));

    String pickNick(String text, {required bool context}) {
      for (final re in _nickJson) {
        final m = re.firstMatch(text);
        if (m != null) {
          final v = _clean(m.group(1)!);
          if (_okNick(v, uid)) return v;
        }
      }
      if (context) {
        for (final re in _nickContext) {
          final m = re.firstMatch(text);
          if (m != null) {
            final v = _clean(m.group(1)!);
            if (_okNick(v, uid)) return v;
          }
        }
      }
      return '';
    }

    String pickAvatar(String text) {
      for (final re in _avatarJson) {
        final m = re.firstMatch(text);
        if (m != null) {
          final v = _clean(m.group(1)!);
          if (v.startsWith('http')) return v;
        }
      }
      final s = _avatarSrcRe.firstMatch(text);
      if (s != null) return s.group(1)!;
      final u = _avatarUrlRe.firstMatch(text);
      if (u != null) return u.group(0)!;
      return '';
    }

    String pickLevel(String text) {
      for (final re in _levelRes) {
        final m = re.firstMatch(text);
        if (m != null) {
          final n = int.tryParse(m.group(1)!) ?? 0;
          if (n > 0 && n <= 200) return m.group(1)!;
        }
      }
      return '';
    }

    for (final w in windows) {
      if (out.nick.isEmpty) out.nick = pickNick(w, context: true);
      if (out.avatar.isEmpty) out.avatar = pickAvatar(w);
      if (out.level.isEmpty) out.level = pickLevel(w);
    }
    if (global) {
      if (out.nick.isEmpty) out.nick = pickNick(body, context: false);
      if (out.avatar.isEmpty) out.avatar = pickAvatar(body);
      if (out.level.isEmpty) out.level = pickLevel(body);
    }
    if (hyId.value.isEmpty) {
      final h = _hyIdRe.firstMatch(body);
      if (h != null) hyId.value = h.group(0)!;
    }
    return out;
  }

  bool _okNick(String v, String uid) {
    if (v.isEmpty || v.length > 30) return false;
    if (_badNicks.contains(v)) return false;
    if (v == uid) return false;
    if (v.startsWith('http')) return false;
    if (v.contains('<') || v.contains('>') || v.contains('{') || v.contains('}') || v.contains('\\')) {
      return false;
    }
    if (RegExp(r'^\d{6,}$').hasMatch(v)) return false;
    return true;
  }

  String _clean(String s) => _decodeUnicode(s).trim();

  String _decodeUnicode(String s) => s.replaceAllMapped(
        RegExp(r'\\u([0-9a-fA-F]{4})'),
        (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
      );

  String _unescapeHtml(String s) {
    var out = s
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ');
    out = out.replaceAllMapped(RegExp(r'&#(\d{2,5});'), (m) {
      final c = int.tryParse(m.group(1)!) ?? 0;
      return (c > 0 && c < 0x10FFFF) ? String.fromCharCode(c) : '';
    });
    return out.replaceAll('&amp;', '&');
  }

  Future<void> clear() async {
    nickname.value = '';
    avatar.value = '';
    uid.value = '';
    level.value = '';
    hyId.value = '';
    error.value = '';
    diag.value = '';
    updatedAt.value = 0;
    nickManual.value = false;
    levelManual.value = false;
    logged.value = false;
    try {
      final p = await SharedPreferences.getInstance();
      for (final k in const [
        _kNick, _kAvatar, _kUid, _kLevel, _kHyId, _kTs, _kNickManual, _kLevelManual,
      ]) {
        await p.remove(k);
      }
    } catch (_) {}
  }
}
