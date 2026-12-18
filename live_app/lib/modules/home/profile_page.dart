import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:live_core/live_core.dart';
import 'package:live_app/core/notify_manager.dart';
import 'package:live_app/core/user_profile.dart';

import '../settings/settings_page.dart';
import 'about_page.dart';
import 'follow_store.dart';
import 'history_page.dart';
import 'history_store.dart';
import 'home_page.dart';
import 'notice_page.dart';

const _kOrangeHi = Color(0xFFFFA83D);
const _kOrangeLo = Color(0xFFFF5A00);
const _kCyan = Color(0xFF4CB7FF);
const _kGreen = Color(0xFF3E9E4C);
const _kAmber = Color(0xFFFFB25E);
const _kRed = Color(0xFFE5484D);
const _kViolet = Color(0xFF9A4FE0);

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});
  static ValueChanged<int>? onJumpTab;
  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _noticeOn = false;

  @override
  void initState() {
    super.initState();
    LiveNotifyManager.to.isEnabled().then((v) {
      if (mounted) setState(() => _noticeOn = v);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      UserProfile.to.ensureLoaded();
    });
  }

  Future<void> _refreshAll() async {
    final v = await LiveNotifyManager.to.isEnabled();
    if (mounted) setState(() => _noticeOn = v);
    if (UserProfile.to.logged.value) await UserProfile.to.refresh();
  }

  Future<void> _logout() async {
    final ok = await Get.dialog<bool>(AlertDialog(
      backgroundColor: kCard,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('退出登录', style: TextStyle(color: kText, fontSize: 17, fontWeight: FontWeight.w800)),
      content: const Text('退出后将清除本地 Cookie 与账号资料，确定继续？',
          style: TextStyle(color: kSub, fontSize: 13, height: 1.5)),
      actions: [
        TextButton(onPressed: () => Get.back(result: false), child: const Text('取消', style: TextStyle(color: kSub))),
        TextButton(onPressed: () => Get.back(result: true), child: const Text('退出', style: TextStyle(color: _kRed, fontWeight: FontWeight.w700))),
      ],
    ));
    if (ok != true) return;
    try { HuyaLoginManager().logout(); } catch (_) {}
    await UserProfile.to.clear();
    Get.snackbar('已退出', '登录态与资料已清除', snackPosition: SnackPosition.BOTTOM);
  }

  String _agoText(int ts) {
    if (ts <= 0) return '尚未同步';
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts));
    if (d.inSeconds < 60) return '刚刚';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        color: kAccent,
        backgroundColor: kCard,
        onRefresh: _refreshAll,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 190),
          children: [
            _identityHero(),
            const SizedBox(height: 12),
            _statsCard(),
            const SizedBox(height: 20),
            _section('账号资料'),
            const SizedBox(height: 8),
            _accountGroup(),
            const SizedBox(height: 20),
            _section('我的服务'),
            const SizedBox(height: 8),
            _group([
              _row(Icons.history_outlined, _kCyan, '观看历史', '最近进入的直播间',
                  () => Get.to(() => const HistoryPage())),
              _divider(),
              _row(Icons.subscriptions_outlined, kAccent, '我的订阅', '查看已关注的主播',
                  () => ProfilePage.onJumpTab?.call(2)),
            ]),
            const SizedBox(height: 20),
            _section('消息与系统'),
            const SizedBox(height: 8),
            _group([
              _row(Icons.notifications_outlined, _kAmber, '消息通知', '开播提醒开关',
                  () => Get.to(() => const NoticePage())),
              _divider(),
              _row(Icons.settings_outlined, kSub, '设置', '播放 / 调试',
                  () => Get.to(() => const SettingsPage())),
              _divider(),
              _row(Icons.info_outline, _kCyan, '关于 HuyaLive', '开发者：白薯 + qwen3.8Max',
                  () => Get.to(() => const AboutPage())),
            ]),
            const SizedBox(height: 24),
            Obx(() => UserProfile.to.logged.value
                ? GestureDetector(
                    onTap: _logout,
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      decoration: BoxDecoration(
                        color: kCard,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: _kRed.withOpacity(0.28)),
                      ),
                      child: const Center(
                        child: Text('退出登录',
                            style: TextStyle(color: _kRed, fontSize: 15, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  )
                : const SizedBox.shrink()),
          ],
        ),
      ),
    );
  }

  // ── 身份 Hero：真实头像 + 真实昵称 ────────────────────────────────
  Widget _identityHero() {
    return Obx(() {
      final p = UserProfile.to;
      final logged = p.logged.value;
      final nick = p.nickname.value;
      final av = p.avatar.value;
      final id = p.uid.value;
      final lv = p.level.value;
      final busy = p.loading.value;
      final err = p.error.value;

      final displayName = !logged
          ? '点击登录'
          : (nick.isNotEmpty ? nick : (busy ? '正在读取资料…' : '虎牙用户'));

      return GestureDetector(
        onTap: () => logged ? p.refresh() : Get.toNamed('/huya_login'),
        child: Container(
          decoration: BoxDecoration(
            color: kCard,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: kLine),
            boxShadow: const [BoxShadow(color: Color(0x14FF5A00), blurRadius: 22, offset: Offset(0, 8))],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            // 橙色渐变头带
            Container(
              padding: const EdgeInsets.fromLTRB(16, 18, 14, 18),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [_kOrangeHi, kAccent, _kOrangeLo],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Stack(children: [
                Positioned(
                  right: -30, top: -40,
                  child: Container(
                    width: 130, height: 130,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withOpacity(0.12),
                    ),
                  ),
                ),
                Row(children: [
                  _avatar(av, nick, logged, busy),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (logged && nick.isEmpty && busy)
                        const _Shimmer(width: 132, height: 22)
                      else
                        Text(displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              height: 1.15,
                              shadows: [Shadow(color: Color(0x55A03000), blurRadius: 6, offset: Offset(0, 2))],
                            )),
                      const SizedBox(height: 7),
                      Row(children: [
                        _heroChip(logged ? Icons.verified_user : Icons.login,
                            logged ? '已登录' : '未登录'),
                        if (logged && id.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          _heroChip(Icons.tag, 'UID $id'),
                        ],
                        if (logged && lv.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          _heroChip(Icons.military_tech, 'Lv.$lv'),
                        ],
                      ]),
                    ]),
                  ),
                  if (logged)
                    GestureDetector(
                      onTap: busy ? null : p.refresh,
                      child: Container(
                        width: 34, height: 34,
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.22),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white.withOpacity(0.4)),
                        ),
                        child: busy
                            ? const Padding(
                                padding: EdgeInsets.all(8),
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.refresh, color: Colors.white, size: 18),
                      ),
                    )
                  else
                    const Icon(Icons.chevron_right, color: Colors.white, size: 24),
                ]),
              ]),
            ),
            // 底部说明 / 错误重试
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
              color: err.isNotEmpty ? const Color(0x14FFB25E) : kCard,
              child: Row(children: [
                Icon(
                  err.isNotEmpty
                      ? Icons.error_outline
                      : (logged ? Icons.cloud_done_outlined : Icons.info_outline),
                  size: 15,
                  color: err.isNotEmpty ? const Color(0xFFB07000) : kSub,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    err.isNotEmpty
                        ? err
                        : (logged
                            ? '资料同步于 ${_agoText(p.updatedAt.value)} · 下拉或点按可刷新'
                            : '粘贴 Cookie 登录，解锁真实昵称、头像与弹幕发送'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: err.isNotEmpty ? const Color(0xFF8A5A00) : kSub,
                      fontSize: 11.5,
                      height: 1.4,
                      fontWeight: err.isNotEmpty ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                if (err.isNotEmpty)
                  GestureDetector(
                    onTap: p.refresh,
                    child: const Text('重试',
                        style: TextStyle(color: kAccent, fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
              ]),
            ),
          ]),
        ),
      );
    });
  }

  Widget _avatar(String url, String nick, bool logged, bool busy) {
    const double s = 66;
    Widget inner;
    if (url.isNotEmpty) {
      inner = Image.network(url,
          width: s, height: s, fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _avatarFallback(nick, logged, s));
    } else {
      inner = _avatarFallback(nick, logged, s);
    }
    return SizedBox(
      width: s + 8,
      height: s + 8,
      child: Stack(alignment: Alignment.center, children: [
        Container(
          width: s + 8, height: s + 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withOpacity(0.28),
            border: Border.all(color: Colors.white, width: 2.4),
          ),
        ),
        ClipOval(child: SizedBox(width: s, height: s, child: inner)),
        if (busy && url.isEmpty)
          SizedBox(
            width: s + 8, height: s + 8,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white.withOpacity(0.9)),
          ),
        if (logged)
          Positioned(
            right: 2, bottom: 2,
            child: Container(
              width: 14, height: 14,
              decoration: BoxDecoration(
                color: _kGreen,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _avatarFallback(String nick, bool logged, double s) {
    final ch = logged
        ? (nick.isNotEmpty ? nick.characters.first : '虎')
        : '';
    return Container(
      width: s, height: s,
      decoration: const BoxDecoration(
        gradient: LinearGradient(colors: [Color(0xFFFFC46B), Color(0xFFFF7A00)]),
      ),
      alignment: Alignment.center,
      child: ch.isEmpty
          ? const Icon(Icons.person, color: Colors.white, size: 34)
          : Text(ch,
              style: const TextStyle(
                  color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
    );
  }

  Widget _heroChip(IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.22),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withOpacity(0.34)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 11, color: Colors.white),
        const SizedBox(width: 4),
        Text(text,
            style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700)),
      ]),
    );
  }

  // ── 数据卡 ────────────────────────────────────────────────────
  Widget _statsCard() {
    return Obx(() => Container(
          padding: const EdgeInsets.symmetric(vertical: 15),
          decoration: BoxDecoration(
              color: kCard, borderRadius: BorderRadius.circular(18), border: Border.all(color: kLine)),
          child: Row(children: [
            _stat(Icons.subscriptions_outlined, kAccent, '${FollowStore.to.items.length}', '订阅',
                () => ProfilePage.onJumpTab?.call(2)),
            _vDivider(),
            _stat(Icons.history_outlined, _kCyan, '${HistoryStore.items.length}', '历史',
                () => Get.to(() => const HistoryPage())),
            _vDivider(),
            _stat(Icons.notifications_active_outlined, _kAmber, _noticeOn ? '开' : '关', '提醒',
                () => Get.to(() => const NoticePage())),
          ]),
        ));
  }

  Widget _stat(IconData icon, Color color, String value, String label, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, color: color, size: 16),
            const SizedBox(width: 6),
            Text(value, style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.w800)),
          ]),
          const SizedBox(height: 4),
          Text(label, style: const TextStyle(color: kSub, fontSize: 11)),
        ]),
      ),
    );
  }

  Widget _vDivider() => Container(width: 1, height: 30, color: kLine);

  // ── 账号资料组 ────────────────────────────────────────────────
  Widget _accountGroup() {
    return Obx(() {
      final p = UserProfile.to;
      final logged = p.logged.value;
      return _group([
        _kvRow(Icons.badge_outlined, kAccent, '昵称',
            logged ? (p.nickname.value.isNotEmpty ? p.nickname.value : (p.loading.value ? '读取中…' : '未获取')) : '未登录'),
        _divider(),
        _kvRow(Icons.tag, _kCyan, 'UID', logged ? (p.uid.value.isNotEmpty ? p.uid.value : '—') : '未登录'),
        _divider(),
        _kvRow(Icons.military_tech_outlined, _kViolet, '等级',
            logged ? (p.level.value.isNotEmpty ? 'Lv.${p.level.value}' : '—') : '未登录'),
        _divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(children: [
            Container(
              width: 34, height: 34,
              decoration: BoxDecoration(
                color: _kGreen.withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.sync, color: _kGreen, size: 18),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('资料同步', style: TextStyle(color: kText, fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(logged ? _agoText(p.updatedAt.value) : '登录后可同步',
                    style: const TextStyle(color: kSub, fontSize: 12)),
              ]),
            ),
            GlassButton.custom(
              onTap: () { if (logged && !p.loading.value) p.refresh(); },
              enabled: logged && !p.loading.value,
              height: 34,
              shape: const LiquidRoundedRectangle(borderRadius: 999),
              settings: LiquidGlassSettings(
                glassColor: const Color(0x33FF8800),
                thickness: 14, blur: 2, bodyMode: GlassBodyMode.clear,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text(p.loading.value ? '同步中' : '刷新',
                    style: const TextStyle(color: kAccent, fontSize: 12, fontWeight: FontWeight.w800)),
              ),
            ),
          ]),
        ),
      ]);
    });
  }

  Widget _kvRow(IconData icon, Color color, String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(children: [
        Container(
          width: 34, height: 34,
          decoration: BoxDecoration(color: color.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: color, size: 18),
        ),
        const SizedBox(width: 14),
        Text(k, style: const TextStyle(color: kText, fontSize: 15, fontWeight: FontWeight.w600)),
        const SizedBox(width: 12),
        Expanded(
          child: Text(v,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: kSub, fontSize: 13)),
        ),
      ]),
    );
  }

  Widget _section(String t) =>
      Text(t, style: const TextStyle(color: kSub, fontSize: 13, fontWeight: FontWeight.w600));

  Widget _group(List<Widget> children) => Container(
        decoration: BoxDecoration(
            color: kCard, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
        child: Column(children: children),
      );

  Widget _divider() => Container(height: 0.5, color: kLine, margin: const EdgeInsets.only(left: 62));

  Widget _row(IconData icon, Color color, String title, String sub, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(children: [
          Container(
            width: 34, height: 34,
            decoration: BoxDecoration(color: color.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: color, size: 19),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(color: kText, fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(sub, style: const TextStyle(color: kSub, fontSize: 12)),
            ]),
          ),
          const Icon(Icons.chevron_right, color: Color(0xFFC4C9CF), size: 18),
        ]),
      ),
    );
  }
}

class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.width, required this.height});
  final double width;
  final double height;
  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _ac =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() { _ac.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: AnimatedBuilder(
        animation: _ac,
        builder: (_, __) {
          final t = _ac.value * 2 - 1;
          return ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment(t - 1, 0),
                  end: Alignment(t + 1, 0),
                  colors: [
                    Colors.white.withOpacity(0.22),
                    Colors.white.withOpacity(0.55),
                    Colors.white.withOpacity(0.22),
                  ],
                ),
              ),
              child: const SizedBox.expand(),
            ),
          );
        },
      ),
    );
  }
}
