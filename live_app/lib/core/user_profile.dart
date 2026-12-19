import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:live_core/live_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'huya_wup.dart';

/// 登录用户真实资料
///
/// 采信规则（防「金铲铲之战赛事」那类污染）：
///   · 只在 **UID 邻域**（±1200 字符）里取字段 —— 推荐位主播块里是他们自己的 uid；
///   · 昵称必须满足其一：与 hy_xxx 邻接 / 官方 JSON 键 / 个人中心专属 class；
///   · 首页额外要求 **同窗口出现头像 URL** 才采信；
///   · 等级范围 1–120，多候选不猜。
/// WUP 与 HTML 并发；WUP 不通时 HTML 仍可得，另有「从抓包导入」离线通道。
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

  static const int _schema = 4;
  static const _kSchema = 'up_schema';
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
    RegExp(r'"nick"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"sNick"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"nickName"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"sNickname"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"nickname"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"uNick"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"yyNick"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"userName"\s*:\s*"([^"]{1,32})"'),
    RegExp(r'"username"\s*:\s*"([^"]{1,32})"'),
    RegExp(r"'nick'\s*:\s*'([^']{1,32})'"),
  ];

  static final List<RegExp> _nickHtml = [
    RegExp(r'class="nick"[^>]*>\s*([^<]{1,32})\s*<'),
    RegExp(r'class="nickname"[^>]*>\s*([^<]{1,32})\s*<'),
    RegExp(r'class="user-name"[^>]*>\s*([^<]{1,32})\s*<'),
    RegExp(r'class="username"[^>]*>\s*([^<]{1,32})\s*<'),
    RegExp(r'class="user-nick"[^>]*>\s*([^<]{1,32})\s*<'),
    RegExp(r'id="nick"[^>]*>\s*([^<]{1,32})\s*<'),
  ];

  static final List<RegExp> _avatarJson = [
    RegExp(r'"avatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"sAvatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatarUrl"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatar"\s*:\s*"([^"]{4,300})"'),
  ];
  static final RegExp _avatarSrc =
      RegExp(r'src="([^"]*msstatic\.com/avatar/[^"]+)"');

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
    '关注', '订阅', '历史', '搜索', '消息', '通知', '客服', '帮助', '账号资料',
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
      final ver = p.getInt(_kSchema) ?? 1;
      avatar.value = p.getString(_kAvatar) ?? '';
      uid.value = p.getString(_kUid) ?? '';
      hyId.value = p.getString(_kHyId) ?? '';
      if (ver >= _schema) {
        nickname.value = p.getString(_kNick) ?? '';
        level.value = p.getString(_kLevel) ?? '';
        nickManual.value = p.getBool(_kNickManual) ?? false;
        levelManual.value = p.getBool(_kLevelManual) ?? false;
        updatedAt.value = p.getInt(_kTs) ?? 0;
      } else {
        for (final k in const [_kNick, _kLevel, _kNickManual, _kLevelManual, _kTs]) {
          await p.remove(k);
        }
        await p.setInt(_kSchema, _schema);
        diag.value = '已清除旧版本写入的错误昵称 / 等级，正在重新取数…';
      }
    } catch (_) {}
    _restored = true;
    _syncFromManager();
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt(_kSchema, _schema);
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
    if (nickname.isEmpty || avatar.isEmpty) ensureLoaded();
  }

  void ensureLoaded() {
    if (!logged.value || _fetching) return;
    if (nickname.isNotEmpty && avatar.isNotEmpty) return;
    refresh();
  }

  bool _okNick(String v, String uid) {
    if (v.isEmpty || v.length > 32) return false;
    if (_badNicks.contains(v)) return false;
    if (v == uid) return false;
    if (v.startsWith('http')) return false;
    if (v.contains('<') || v.contains('>') || v.contains('{') ||
        v.contains('}') || v.contains('\\') || v.contains('=')) return false;
    if (RegExp(r'^\d{6,}$').hasMatch(v)) return false;
    return true;
  }

  String _decodeU(String s) => s.replaceAllMapped(
        RegExp(r'\\u([0-9a-fA-F]{4})'),
        (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
      );

  String _unescape(String s) {
    var out = s
        .replaceAll(r'\/', '/')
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

  String _pickNick(String t, String uid, {required bool html}) {
    final adj = HuyaProfileApi.nickBeforeHy.firstMatch(t);
    if (adj != null && _okNick(adj.group(1)!, uid)) return adj.group(1)!;
    for (final re in _nickJson) {
      final m = re.firstMatch(t);
      if (m != null) {
        final v = _decodeU(m.group(1)!).trim();
        if (_okNick(v, uid)) return v;
      }
    }
    if (html) {
      for (final re in _nickHtml) {
        final m = re.firstMatch(t);
        if (m != null) {
          final v = _decodeU(m.group(1)!).trim();
          if (_okNick(v, uid)) return v;
        }
      }
    }
    return '';
  }

  String _pickAvatar(String t) {
    for (final re in _avatarJson) {
      final m = re.firstMatch(t);
      if (m != null && m.group(1)!.startsWith('http')) return m.group(1)!;
    }
    final s = _avatarSrc.firstMatch(t);
    if (s != null) return s.group(1)!;
    return HuyaProfileApi.avatarUrl.firstMatch(t)?.group(0) ?? '';
  }

  String _pickLevel(String t) {
    for (final re in _levelRes) {
      final m = re.firstMatch(t);
      if (m != null) {
        final n = int.tryParse(m.group(1)!) ?? 0;
        if (n > 0 && n <= 120) return m.group(1)!;
      }
    }
    return '';
  }

  /// UID 邻域扫描；requireAvatar=true 时昵称需同窗口有头像才采信
  HuyaBaseInfo _scanUidWindows(String raw, String uid, {required bool requireAvatar}) {
    final out = HuyaBaseInfo();
    if (raw.isEmpty || uid.isEmpty) return out;
    final body = _unescape(raw);
    String nick = '', av = '', hy = '', lv = '';
    final excerpts = <String>[];

    for (final m in RegExp(uid).allMatches(body).take(6)) {
      final s = (m.start - 1200).clamp(0, body.length);
      final e = (m.start + 1200).clamp(0, body.length);
      final w = body.substring(s, e);
      if (excerpts.length < 2) {
        final cs = (m.start - 160).clamp(0, body.length);
        final ce = (m.start + 220).clamp(0, body.length);
        excerpts.add(body.substring(cs, ce).replaceAll(RegExp(r'\s+'), ' '));
      }
      final wAv = _pickAvatar(w);
      if (av.isEmpty && wAv.isNotEmpty) av = wAv;
      if (hy.isEmpty) hy = HuyaProfileApi.hyIdRe.firstMatch(w)?.group(0) ?? '';
      if (lv.isEmpty) lv = _pickLevel(w);
      if (nick.isEmpty) {
        final trust = !requireAvatar || wAv.isNotEmpty || hy.isNotEmpty;
        if (trust) nick = _pickNick(w, uid, html: true);
      }
    }
    return HuyaBaseInfo(
      nick: nick, avatar: av, hyId: hy, level: lv,
      diag: excerpts.isEmpty ? '' : 'UID 邻域片段:\n  ${excerpts.join("\n  ")}',
    );
  }

  Future<String> _get(String url, String cookie) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 7));
      req.persistentConnection = true;
      req.headers.set('User-Agent',
          'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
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
      final wupF = HuyaProfileApi.baseInfo(cookie);
      final icenterF = _get('https://i.huya.com/', cookie);
      final homeF = _get('https://www.huya.com/', cookie);

      final base = await wupF;
      log.add(base.diag);
      if (nick.isEmpty && base.nick.isNotEmpty) nick = base.nick;
      if (av.isEmpty && base.avatar.isNotEmpty) av = base.avatar;
      if (base.hyId.isNotEmpty) hyId.value = base.hyId;

      final icenter = await icenterF;
      if (icenter.isEmpty) {
        log.add('✗ 个人中心 — 无响应');
      } else {
        // 个人中心是本人页面：可全局取
        final body = _unescape(icenter);
        final n = _pickNick(body, '$id', html: true);
        final a = _pickAvatar(body);
        final h = HuyaProfileApi.hyIdRe.firstMatch(body)?.group(0) ?? '';
        final l = _pickLevel(body);
        final hits = <String>[];
        if (nick.isEmpty && n.isNotEmpty) { nick = n; hits.add('昵称'); }
        if (av.isEmpty && a.isNotEmpty) { av = a; hits.add('头像'); }
        if (lv.isEmpty && l.isNotEmpty) { lv = l; hits.add('等级'); }
        if (hyId.value.isEmpty && h.isNotEmpty) hyId.value = h;
        log.add(hits.isEmpty
            ? '· 个人中心 ${icenter.length}B — SPA 壳，无内联字段'
            : '✓ 个人中心 — ${hits.join("/")}');
      }

      final home = await homeF;
      if (home.isEmpty) {
        log.add('✗ 虎牙首页 — 无响应');
      } else {
        final p = _scanUidWindows(home, '$id', requireAvatar: true);
        final hits = <String>[];
        if (nick.isEmpty && p.nick.isNotEmpty) { nick = p.nick; hits.add('昵称'); }
        if (av.isEmpty && p.avatar.isNotEmpty) { av = p.avatar; hits.add('头像'); }
        if (lv.isEmpty && p.level.isNotEmpty) { lv = p.level; hits.add('等级'); }
        if (hyId.value.isEmpty && p.hyId.isNotEmpty) hyId.value = p.hyId;
        log.add(hits.isEmpty
            ? '· 虎牙首页 ${home.length}B — UID 邻域未命中\n${p.diag}'
            : '✓ 虎牙首页 UID 邻域 — ${hits.join("/")}');
      }

      if (lv.isEmpty) {
        final (l, d) = await HuyaProfileApi.level(cookie);
        log.add(d);
        if (l.isNotEmpty) lv = l;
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
      error.value = missing.isEmpty
          ? ''
          : '未获取到${missing.join("、")} · 可用「从抓包导入」一键补全';
      diag.value = log.join('\n');
    } catch (e) {
      error.value = '网络异常 · 可用「从抓包导入」补全';
      diag.value = '${log.join("\n")}\n! 异常：$e';
    } finally {
      _fetching = false;
      loading.value = false;
    }
  }

  Future<String> importFromCapture(String text) async {
    final r = HuyaProfileApi.parseCapture(text);
    if (!r.useful && r.hyId.isEmpty && r.level.isEmpty) return r.diag;
    if (r.nick.isNotEmpty) {
      nickname.value = r.nick;
      nickManual.value = false;
    }
    if (r.avatar.isNotEmpty) avatar.value = r.avatar;
    if (r.hyId.isNotEmpty) hyId.value = r.hyId;
    if (r.level.isNotEmpty && !levelManual.value) level.value = r.level;
    updatedAt.value = DateTime.now().millisecondsSinceEpoch;
    error.value = nickname.isEmpty ? '未识别到昵称，可手动填写' : '';
    diag.value = '${diag.value}\n${r.diag}'.trim();
    await _persist();
    return r.diag;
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
    final n = int.tryParse(t) ?? 0;
    if (n <= 0 || n > 120) return;
    level.value = t;
    levelManual.value = true;
    updatedAt.value = DateTime.now().millisecondsSinceEpoch;
    await _persist();
  }

  Future<void> clearManual() async {
    nickManual.value = false;
    levelManual.value = false;
    nickname.value = '';
    level.value = '';
    await _persist();
    await refresh();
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
      await p.setInt(_kSchema, _schema);
    } catch (_) {}
  }
}
