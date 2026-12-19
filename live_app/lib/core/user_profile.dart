import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:live_core/live_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'huya_wup.dart';

/// 登录用户真实资料
///
/// ★ 昵称 / 等级 / 虎牙号 **只来自官方 WUP 接口**，绝不从 HTML 猜。
///   （上一版用「头像 URL 邻域」抓首页，捞到了推荐位主播「金铲铲之战赛事」
///     和别人的 Lv.999 —— 该路径已彻底移除。）
/// ★ HTML 只用于补头像，且必须在 UID 邻域内、且已有 WUP 确认的昵称时才启用。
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

  /// schema 2：清除 v1 写入的污染昵称 / 等级
  static const int _schema = 2;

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

  static final RegExp _avatarUrlRe =
      RegExp(r'https?://[a-zA-Z0-9.\-]*msstatic\.com/avatar/[^"\s<>\\)]+');
  static final RegExp _avatarSrcRe =
      RegExp(r'src="([^"]*msstatic\.com/avatar/[^"]+)"');
  static final List<RegExp> _avatarJson = [
    RegExp(r'"avatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"sAvatar180"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatarUrl"\s*:\s*"([^"]{4,300})"'),
    RegExp(r'"avatar"\s*:\s*"([^"]{4,300})"'),
  ];
  static final RegExp _hyIdRe = RegExp(r'hy_\d{6,}');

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
        // ★ 一次性清掉被污染的昵称 / 等级（头像正确，保留）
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
    if (nickname.isEmpty || avatar.isEmpty || level.isEmpty) ensureLoaded();
  }

  void ensureLoaded() {
    if (!logged.value || _fetching) return;
    if (nickname.isNotEmpty && avatar.isNotEmpty && level.isNotEmpty) return;
    refresh();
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
      // ① 官方接口：昵称 / 头像 / 虎牙号
      final base = await HuyaProfileApi.baseInfo(cookie);
      log.add(base.diag);
      if (nick.isEmpty && base.nick.isNotEmpty) nick = base.nick;
      if (av.isEmpty && base.avatar.isNotEmpty) av = base.avatar;
      if (base.hyId.isNotEmpty) hyId.value = base.hyId;

      // ② 官方接口：等级（不唯一就不猜）
      if (lv.isEmpty) {
        final (l, d) = await HuyaProfileApi.level(cookie);
        log.add(d);
        if (l.isNotEmpty) lv = l;
      }

      // ③ 仅当昵称已由官方确认、且还缺头像时，才用 HTML 补头像（UID 邻域）
      if (av.isEmpty && nick.isNotEmpty && id > 0) {
        final body = await _get('https://www.huya.com/', cookie);
        final found = _avatarNearUid(body, '$id');
        if (found.isNotEmpty) {
          av = found;
          log.add('✓ 首页 UID 邻域 — 补头像');
        } else {
          log.add('· 首页 UID 邻域 — 未找到头像');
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

  /// 只在 UID 出现处的邻域里找头像 —— 不碰推荐位
  String _avatarNearUid(String raw, String uid) {
    if (raw.isEmpty || uid.isEmpty) return '';
    final body = raw.replaceAll(r'\/', '/');
    for (final m in RegExp(uid).allMatches(body).take(6)) {
      final s = (m.start - 900).clamp(0, body.length);
      final e = (m.start + 900).clamp(0, body.length);
      final w = body.substring(s, e);
      for (final re in _avatarJson) {
        final h = re.firstMatch(w);
        if (h != null) {
          final v = h.group(1)!;
          if (v.startsWith('http')) return v;
        }
      }
      final src = _avatarSrcRe.firstMatch(w);
      if (src != null) return src.group(1)!;
      final url = _avatarUrlRe.firstMatch(w);
      if (url != null) return url.group(0)!;
    }
    return '';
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
