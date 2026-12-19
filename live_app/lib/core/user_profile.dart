import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:live_core/live_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'huya_wup.dart';

/// 登录用户真实资料
///
/// 权威源 = https://i.huya.com/ （服务端渲染，已用真实 HTML 核对选择器）：
///   昵称  <h2 class="uesr_n">sandcarving</h2>   ← 官方把 user 拼成 uesr
///   等级  <span class="c-lv">LV1</span>          ← 大写 LV，需忽略大小写
///   头像  <img class="user_icon" src="…msstatic.com/avatar/…">
///   基础  年龄 / 性别 / 所在地 / 个性签名
/// 虎牙号 <i id="huyaNum"> 由 JS 填充，HTML 里为空 → 交给 WUP 兜底。
/// WUP 仅在 HTML 缺字段时才发起；首页抓取已彻底移除（会捞到推荐位主播）。
class UserProfile extends GetxService {
  static UserProfile get to => Get.find();

  final logged = false.obs;
  final nickname = ''.obs;
  final avatar = ''.obs;
  final uid = ''.obs;
  final level = ''.obs;
  final hyId = ''.obs;

  final age = ''.obs;
  final gender = ''.obs;
  final location = ''.obs;
  final signature = ''.obs;

  final loading = false.obs;
  final error = ''.obs;
  final updatedAt = 0.obs;
  final diag = ''.obs;

  final nickManual = false.obs;
  final levelManual = false.obs;

  static const int _schema = 5;
  static const _kSchema = 'up_schema';
  static const _kNick = 'up_nick';
  static const _kAvatar = 'up_avatar';
  static const _kUid = 'up_uid';
  static const _kLevel = 'up_level';
  static const _kHyId = 'up_hyid';
  static const _kAge = 'up_age';
  static const _kGender = 'up_gender';
  static const _kLoc = 'up_loc';
  static const _kSign = 'up_sign';
  static const _kTs = 'up_ts';
  static const _kNickManual = 'up_nick_manual';
  static const _kLevelManual = 'up_level_manual';

  Worker? _versionWorker;
  bool _fetching = false;
  bool _restored = false;

  // ── 已核对的虎牙个人中心选择器 ────────────────────────────────
  static final RegExp _reNick =
      RegExp(r'class="uesr_n"[^>]*>\s*([^<]+?)\s*<');
  static final RegExp _reNickAlt = RegExp(
      r'class="(?:user_n|user-n|uesr-n|nick|nickname|user-name|username)"[^>]*>\s*([^<]+?)\s*<');
  static final RegExp _reNickJson =
      RegExp(r'"(?:nick|sNick|nickName|nickname|sNickname)"\s*:\s*"([^"]{1,32})"');

  static final RegExp _reLv =
      RegExp(r'class="c-lv"[^>]*>\s*(?:lv)\.?\s*(\d{1,3})\s*<', caseSensitive: false);
  static final RegExp _reLvLoose =
      RegExp(r'\blv\.?\s*(\d{1,3})', caseSensitive: false);

  static final RegExp _reAvatar =
      RegExp(r'class="user_icon"[^>]*src="([^"]+)"');
  static final RegExp _reAvatarRev =
      RegExp(r'src="([^"]+)"[^>]*class="user_icon"');
  static final RegExp _reAvatarAny =
      RegExp(r'src="([^"]*msstatic\.com/avatar/[^"]+)"');

  static final RegExp _reHy = RegExp(r'id="huyaNum"[^>]*>\s*([^<\s]+)\s*<');

  static final RegExp _reAge = RegExp(r'年龄:\s*<span>\s*([^<]+?)\s*</span>');
  static final RegExp _reGender = RegExp(r'性别:\s*<span>\s*([^<]+?)\s*</span>');
  static final RegExp _reLoc = RegExp(r'所在地:\s*<span>\s*([^<]+?)\s*</span>');
  static final RegExp _reSign = RegExp(r'个性签名:\s*<span>\s*([^<]+?)\s*</span>');

  static const Set<String> _badNicks = {
    'null', 'undefined', 'false', 'true', '0', '虎牙', '虎牙直播', 'huya', 'HUYA',
    '登录', '注册', '首页', '下载', '开播', '我的', '个人中心', '设置', '退出',
    '游客', '匿名', '昵称', '用户名', '主播', '直播间', '更多', '全部', '推荐',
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
      age.value = p.getString(_kAge) ?? '';
      gender.value = p.getString(_kGender) ?? '';
      location.value = p.getString(_kLoc) ?? '';
      signature.value = p.getString(_kSign) ?? '';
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
        diag.value = '已升级取数规则（uesr_n / 大写 LV），正在重新取数…';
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
      await p.setString(_kAge, age.value);
      await p.setString(_kGender, gender.value);
      await p.setString(_kLoc, location.value);
      await p.setString(_kSign, signature.value);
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
      age.value = '';
      gender.value = '';
      location.value = '';
      signature.value = '';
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

  bool _okNick(String v) {
    final t = v.trim();
    if (t.isEmpty || t.length > 32) return false;
    if (_badNicks.contains(t)) return false;
    if (t == uid.value) return false;
    if (t.startsWith('http')) return false;
    if (t.contains('<') || t.contains('>') || t.contains('{') ||
        t.contains('}') || t.contains('\\') || t.contains('=')) return false;
    if (RegExp(r'^\d{6,}$').hasMatch(t)) return false;
    return true;
  }

  /// 解析个人中心 HTML（权威）
  HuyaBaseInfo _parseICenter(String raw) {
    if (raw.isEmpty) return HuyaBaseInfo(diag: '✗ 个人中心 — 无响应');
    final body = _unescape(raw);
    final hits = <String>[];

    String nick = '';
    for (final re in [_reNick, _reNickAlt, _reNickJson]) {
      final m = re.firstMatch(body);
      if (m != null) {
        final v = _decodeU(m.group(1)!).trim();
        if (_okNick(v)) {
          nick = v;
          hits.add('昵称(${re == _reNick ? "uesr_n" : re == _reNickJson ? "json" : "alt"})');
          break;
        }
      }
    }

    String lv = '';
    final lm = _reLv.firstMatch(body) ?? _reLvLoose.firstMatch(body);
    if (lm != null) {
      final n = int.tryParse(lm.group(1)!) ?? 0;
      if (n > 0 && n <= 120) {
        lv = lm.group(1)!;
        hits.add('等级(c-lv=$lv)');
      }
    }

    String av = '';
    final am = _reAvatar.firstMatch(body) ??
        _reAvatarRev.firstMatch(body) ??
        _reAvatarAny.firstMatch(body);
    if (am != null) {
      av = am.group(1)!;
      hits.add('头像(user_icon)');
    }

    String hy = '';
    final hm = _reHy.firstMatch(body);
    if (hm != null && hm.group(1)!.trim().isNotEmpty) {
      hy = hm.group(1)!.trim();
      hits.add('虎牙号');
    }
    if (hy.isEmpty) {
      hy = HuyaProfileApi.hyIdRe.firstMatch(body)?.group(0) ?? '';
      if (hy.isNotEmpty) hits.add('虎牙号(文本)');
    }

    String pick(RegExp re) {
      final m = re.firstMatch(body);
      if (m == null) return '';
      return m.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim();
    }

    final a = pick(_reAge);
    final g = pick(_reGender);
    final l = pick(_reLoc);
    final s = pick(_reSign);
    if (a.isNotEmpty) age.value = a;
    if (g.isNotEmpty) gender.value = g;
    if (l.isNotEmpty) location.value = l;
    if (s.isNotEmpty) signature.value = s;
    if (a.isNotEmpty || g.isNotEmpty || l.isNotEmpty) hits.add('基础信息');

    String excerpt = '';
    if (nick.isEmpty) {
      final at = body.indexOf('mod-user-center');
      if (at >= 0) {
        final e = (at + 420).clamp(0, body.length);
        excerpt = body.substring(at, e).replaceAll(RegExp(r'\s+'), ' ');
      }
    }

    return HuyaBaseInfo(
      nick: nick,
      avatar: av,
      hyId: hy,
      level: lv,
      diag: hits.isEmpty
          ? '· 个人中心 ${raw.length}B — 未命中${excerpt.isEmpty ? "" : "\n  片段: $excerpt"}'
          : '✓ 个人中心 ${raw.length}B — ${hits.join(" / ")}',
    );
  }

  /// 通用文本解析（「从抓包导入」用）：HTML 与 WUP 响应都吃
  HuyaBaseInfo _parseAny(String text) {
    if (text.trim().isEmpty) return HuyaBaseInfo(diag: '空文本');
    final body = _unescape(text);

    String nick = '';
    for (final re in [_reNick, _reNickAlt, _reNickJson]) {
      final m = re.firstMatch(body);
      if (m != null) {
        final v = _decodeU(m.group(1)!).trim();
        if (_okNick(v)) {
          nick = v;
          break;
        }
      }
    }
    // WUP 响应里昵称是独立字符串，紧邻 hy_ 之前；去掉可能被误吞的 head 数字
    if (nick.isEmpty) {
      final adj = RegExp(r'([A-Za-z0-9_\u4e00-\u9fa5\-]{2,32})hy_\d{6,}').firstMatch(body);
      if (adj != null) {
        var v = adj.group(1)!;
        if (v.length > 3 && RegExp(r'\d$').hasMatch(v)) {
          v = v.substring(0, v.length - 1);
        }
        if (_okNick(v)) nick = v;
      }
    }

    final av = _reAvatar.firstMatch(body)?.group(1) ??
        _reAvatarRev.firstMatch(body)?.group(1) ??
        _reAvatarAny.firstMatch(body)?.group(1) ??
        HuyaProfileApi.avatarUrl.firstMatch(body)?.group(0) ??
        '';
    final hy = _reHy.firstMatch(body)?.group(1)?.trim() ??
        HuyaProfileApi.hyIdRe.firstMatch(body)?.group(0) ??
        '';
    String lv = '';
    final lm = _reLv.firstMatch(body) ?? _reLvLoose.firstMatch(body);
    if (lm != null) {
      final n = int.tryParse(lm.group(1)!) ?? 0;
      if (n > 0 && n <= 120) lv = lm.group(1)!;
    }
    return HuyaBaseInfo(
      nick: nick, avatar: av, hyId: hy, level: lv,
      diag: '导入：昵称="${nick.isEmpty ? "未识别" : nick}" '
          '头像=${av.isEmpty ? "无" : "有"} '
          '虎牙号=${hy.isEmpty ? "无" : hy} 等级=${lv.isEmpty ? "无" : lv}',
    );
  }

  Future<String> _get(String url, String cookie) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 7));
      req.persistentConnection = true;
      req.followRedirects = true;
      req.headers.set('User-Agent',
          'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
      req.headers.set('Referer', 'https://i.huya.com/');
      req.headers.set('Accept',
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8');
      req.headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
      req.headers.set('Cookie', cookie);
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
      // ① 权威源：个人中心 HTML
      final html = await _get('https://i.huya.com/', cookie);
      final p = _parseICenter(html);
      log.add(p.diag);
      if (nick.isEmpty && p.nick.isNotEmpty) nick = p.nick;
      if (av.isEmpty && p.avatar.isNotEmpty) av = p.avatar;
      if (lv.isEmpty && p.level.isNotEmpty) lv = p.level;
      if (hyId.value.isEmpty && p.hyId.isNotEmpty) hyId.value = p.hyId;

      // ② 仅在 HTML 缺字段时才走 WUP（避免白等）
      if (nick.isEmpty || av.isEmpty || hyId.value.isEmpty) {
        final base = await HuyaProfileApi.baseInfo(cookie);
        log.add(base.diag);
        if (nick.isEmpty && base.nick.isNotEmpty) nick = base.nick;
        if (av.isEmpty && base.avatar.isNotEmpty) av = base.avatar;
        if (hyId.value.isEmpty && base.hyId.isNotEmpty) hyId.value = base.hyId;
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
    final r = _parseAny(text);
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
    age.value = '';
    gender.value = '';
    location.value = '';
    signature.value = '';
    error.value = '';
    diag.value = '';
    updatedAt.value = 0;
    nickManual.value = false;
    levelManual.value = false;
    logged.value = false;
    try {
      final p = await SharedPreferences.getInstance();
      for (final k in const [
        _kNick, _kAvatar, _kUid, _kLevel, _kHyId, _kAge, _kGender, _kLoc, _kSign,
        _kTs, _kNickManual, _kLevelManual,
      ]) {
        await p.remove(k);
      }
      await p.setInt(_kSchema, _schema);
    } catch (_) {}
  }
}
