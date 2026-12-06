import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:live_core/live_core.dart';

import 'core/app_settings.dart';
import 'core/auth_state.dart';
import 'core/notify_manager.dart';
import 'core/ui_prefs.dart';
import 'core/user_profile.dart';
import 'modules/home/follow_store.dart';
import 'modules/home/home_page.dart';
import 'modules/home/notice_page.dart';
import 'modules/live_play/background_play.dart';
import 'modules/settings/huya_login_page.dart';

// ─────────────────────────────────────────────────────────────────────────────
// 虎牙橙色板：主色族 + 琥珀高光 + 品红强调 + 墨色/奶油中性
// ─────────────────────────────────────────────────────────────────────────────
const _kOrange = Color(0xFFFF7A00);
const _kOrangeHi = Color(0xFFFFA83D);
const _kOrangeLo = Color(0xFFE14E00);
const _kAmber = Color(0xFFFFD08A);
const _kMagenta = Color(0xFFFF3D6E);
const _kCream = Color(0xFFFFF3E4);
const _kInk = Color(0xFF2A1405);
const _kDanger = Color(0xFFFF5A5F);

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Colors.transparent,
  ));
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // ★ 关键：所有注册都是同步的，先 runApp 让首帧立刻可见，
  //   耗时初始化全部搬进 Splash 并带超时，任何一项卡住都不会锁死启动。
  Get.put(AppSettings(), permanent: true);
  Get.put(UserProfile(), permanent: true);
  Get.put(LiveNotifyManager(), permanent: true);
  Get.put(AuthState(), permanent: true);
  Get.put(UiPrefs(), permanent: true);

  // 登录态双向同步桥（带守卫防循环）
  var syncing = false;
  ever<bool>(AuthState.to.loggedIn, (v) {
    if (syncing) return;
    syncing = true;
    if (v) {
      UserProfile.to.logged.value = true;
    } else {
      UserProfile.to.clear();
    }
    syncing = false;
  });
  ever<bool>(UserProfile.to.logged, (v) {
    if (syncing) return;
    syncing = true;
    AuthState.to.loggedIn.value = v;
    syncing = false;
  });

  // 构建期异常不再变成灰屏死路：给一张可读、可重试的卡片
  ErrorWidget.builder = (details) => _BuildFailureCard(message: details.exceptionAsString());

  runApp(const HuyaLiveApp());
}

class HuyaLiveApp extends StatelessWidget {
  const HuyaLiveApp({super.key});

  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      title: 'HuyaLive',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.light(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFFF4F5F6),
        colorScheme: ColorScheme.fromSeed(seedColor: _kOrange, brightness: Brightness.light),
        useMaterial3: true,
      ),
      builder: (context, child) {
        final minimal = Get.isRegistered<UiPrefs>() && UiPrefs.to.minimalGlass.value;
        return Obx(() {
          final useMinimal = Get.isRegistered<UiPrefs>() ? UiPrefs.to.minimalGlass.value : minimal;
          return GlassTheme(
            data: useMinimal ? const GlassThemeData.minimal() : const GlassThemeData.ios27(),
            child: Material(type: MaterialType.transparency, child: child!),
          );
        });
      },
      home: const SplashPage(),
      getPages: [
        GetPage(name: '/notice', page: () => const NoticePage()),
        GetPage(name: '/huya_login', page: () => HuyaLoginPage()),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 启动任务编排：逐项超时 + 降级放行 + 全局看门狗
// ─────────────────────────────────────────────────────────────────────────────
enum _StepStatus { pending, running, ok, degraded }

class _BootStep {
  _BootStep(this.label, this.icon, this.task, this.limit);
  final String label;
  final IconData icon;
  final Future<void> Function() task;
  final Duration limit;
  _StepStatus status = _StepStatus.pending;
}

class _BootController extends ChangeNotifier {
  _BootController() {
    steps = [
      _BootStep('账号会话', Icons.verified_user_outlined,
          () async => HuyaLoginManager.init(), const Duration(seconds: 3)),
      _BootStep('订阅数据', Icons.subscriptions_outlined,
          () async => FollowStore.init(), const Duration(seconds: 3)),
      _BootStep('后台播放', Icons.headphones_outlined,
          () async => BackgroundPlayStore.init(), const Duration(seconds: 3)),
      _BootStep('玻璃材质', Icons.blur_on,
          () async => LiquidGlassWidgets.initialize(), const Duration(milliseconds: 2500)),
    ];
  }

  late final List<_BootStep> steps;
  int completed = 0;
  bool done = false;

  double get progress => steps.isEmpty ? 1 : completed / steps.length;
  int get degradedCount => steps.where((s) => s.status == _StepStatus.degraded).length;

  Future<void> run() async {
    for (final s in steps) {
      s.status = _StepStatus.running;
      notifyListeners();
      try {
        await s.task().timeout(s.limit);
        s.status = _StepStatus.ok;
      } catch (_) {
        // ★ 超时/异常一律降级放行，绝不阻断启动
        s.status = _StepStatus.degraded;
      }
      completed++;
      notifyListeners();
    }
    try {
      AuthState.to.refresh();
    } catch (_) {}
    done = true;
    notifyListeners();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Splash：分层橙光背景 + 呼吸徽标 + 真实启动进度 + 轻触跳过 + 失败可重试
// ─────────────────────────────────────────────────────────────────────────────
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});
  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> with TickerProviderStateMixin {
  late final AnimationController _entrance =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..forward();
  late final AnimationController _ambient =
      AnimationController(vsync: this, duration: const Duration(seconds: 14))..repeat();
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat(reverse: true);

  final _BootController _boot = _BootController();
  Timer? _watchdog;
  Timer? _navCheck;
  bool _navigated = false;
  String? _navError;

  @override
  void initState() {
    super.initState();
    _boot.addListener(_onBoot);
    _boot.run();
    // ★ 全局看门狗：无论初始化多慢，6 秒必定放行
    _watchdog = Timer(const Duration(seconds: 6), _go);
  }

  void _onBoot() {
    if (!mounted) return;
    setState(() {});
    if (_boot.done) {
      Future.delayed(const Duration(milliseconds: 260), _go);
    }
  }

  void _go() {
    if (_navigated || !mounted) return;
    _navigated = true;
    _watchdog?.cancel();
    try {
      AuthState.to.refresh();
    } catch (_) {}
    try {
      Get.offAll(
        () => const HomePage(),
        transition: Transition.fadeIn,
        duration: const Duration(milliseconds: 380),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _navigated = false;
          _navError = '主页加载失败：$e';
        });
      }
      return;
    }
    // ★ 自检：若 1.4s 后 Splash 仍挂载，说明跳转没生效，给出重试入口
    _navCheck = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() {
          _navigated = false;
          _navError = '主页未能打开，可能被异常中断';
        });
      }
    });
  }

  void _retry() {
    _navCheck?.cancel();
    setState(() {
      _navError = null;
      _navigated = false;
    });
    _go();
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    _navCheck?.cancel();
    _boot.removeListener(_onBoot);
    _boot.dispose();
    _entrance.dispose();
    _ambient.dispose();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final bottomPad = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      backgroundColor: _kOrangeLo,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _go, // ★ 轻触任意处立即跳过
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 层 1：漂移橙光网格
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: _ambient,
                builder: (_, __) => CustomPaint(
                  painter: _AuroraPainter(_ambient.value),
                  size: Size.infinite,
                ),
              ),
            ),
            // 层 2：颗粒质感
            const RepaintBoundary(
              child: CustomPaint(painter: _GrainPainter(), size: Size.infinite),
            ),
            // 层 3：顶部/底部压暗，保证文字对比
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x332A1405), Color(0x00000000), Color(0x402A1405)],
                  stops: [0.0, 0.45, 1.0],
                ),
              ),
              child: SizedBox.expand(),
            ),
            // 内容
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(24, 12, 24, 12 + bottomPad),
                child: Column(
                  children: [
                    const Spacer(flex: 3),
                    _logo(),
                    const SizedBox(height: 26),
                    _title(),
                    const Spacer(flex: 2),
                    _navError != null ? _errorCard() : _bootPanel(size),
                    const SizedBox(height: 18),
                    _footer(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _logo() {
    return AnimatedBuilder(
      animation: Listenable.merge([_entrance, _pulse]),
      builder: (_, __) {
        final t = Curves.easeOutBack.transform(_entrance.value.clamp(0.0, 1.0));
        final breath = 1.0 + 0.035 * _pulse.value;
        return Opacity(
          opacity: _entrance.value.clamp(0.0, 1.0),
          child: Transform.scale(
            scale: (0.72 + 0.28 * t) * breath,
            child: SizedBox(
              width: 148,
              height: 148,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // 呼吸光环
                  Container(
                    width: 132 + 16 * _pulse.value,
                    height: 132 + 16 * _pulse.value,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: _kCream.withOpacity(0.30 - 0.16 * _pulse.value), width: 1.4),
                      gradient: RadialGradient(
                        colors: [_kAmber.withOpacity(0.28), Colors.transparent],
                      ),
                    ),
                  ),
                  // 徽标
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(28),
                      boxShadow: [
                        BoxShadow(color: _kInk.withOpacity(0.28), blurRadius: 28, offset: const Offset(0, 12)),
                        BoxShadow(color: _kAmber.withOpacity(0.55), blurRadius: 22, spreadRadius: -6),
                      ],
                    ),
                    child: const Icon(Icons.live_tv, color: _kOrange, size: 52),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _title() {
    return AnimatedBuilder(
      animation: _entrance,
      builder: (_, __) {
        final v = Curves.easeOutCubic.transform(((_entrance.value - 0.25) / 0.75).clamp(0.0, 1.0));
        return Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, 18 * (1 - v)),
            child: Column(
              children: [
                const Text(
                  'HuyaLive',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 36,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                    shadows: [Shadow(color: Color(0x552A1405), blurRadius: 14, offset: Offset(0, 4))],
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white.withOpacity(0.30)),
                  ),
                  child: const Text(
                    '虎牙直播 · 液态玻璃',
                    style: TextStyle(color: _kCream, fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.6),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _bootPanel(Size size) {
    return AnimatedBuilder(
      animation: _entrance,
      builder: (_, __) {
        final v = Curves.easeOutCubic.transform(((_entrance.value - 0.45) / 0.55).clamp(0.0, 1.0));
        return Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, 22 * (1 - v)),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: Container(
                  width: math.min(size.width, 420),
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.16),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.white.withOpacity(0.32)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.bolt, color: _kAmber, size: 16),
                          const SizedBox(width: 6),
                          Text(
                            _boot.done ? '准备就绪' : '正在启动',
                            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800),
                          ),
                          const Spacer(),
                          Text(
                            '${(_boot.progress * 100).round()}%',
                            style: TextStyle(color: _kCream.withOpacity(0.9), fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      // 进度条
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: Stack(
                          children: [
                            Container(height: 5, color: Colors.white.withOpacity(0.20)),
                            AnimatedFractionallySizedBox(
                              duration: const Duration(milliseconds: 320),
                              curve: Curves.easeOutCubic,
                              widthFactor: _boot.progress.clamp(0.02, 1.0),
                              child: Container(
                                height: 5,
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(colors: [_kAmber, Colors.white, _kMagenta]),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final s in _boot.steps) _stepRow(s),
                      if (_boot.degradedCount > 0) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Icon(Icons.info_outline, color: _kAmber, size: 13),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${_boot.degradedCount} 项已降级放行，不影响进入',
                                style: TextStyle(color: _kCream.withOpacity(0.85), fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _stepRow(_BootStep s) {
    Widget trailing;
    Color labelColor;
    switch (s.status) {
      case _StepStatus.pending:
        trailing = Icon(Icons.circle_outlined, size: 14, color: Colors.white.withOpacity(0.35));
        labelColor = Colors.white.withOpacity(0.55);
        break;
      case _StepStatus.running:
        trailing = const SizedBox(
          width: 13,
          height: 13,
          child: CircularProgressIndicator(strokeWidth: 2, color: _kAmber),
        );
        labelColor = Colors.white;
        break;
      case _StepStatus.ok:
        trailing = const Icon(Icons.check_circle, size: 15, color: Color(0xFF7BE495));
        labelColor = Colors.white.withOpacity(0.92);
        break;
      case _StepStatus.degraded:
        trailing = const Icon(Icons.remove_circle_outline, size: 15, color: _kAmber);
        labelColor = Colors.white.withOpacity(0.75);
        break;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(s.icon, size: 15, color: Colors.white.withOpacity(0.8)),
          const SizedBox(width: 9),
          Expanded(
            child: Text(s.label, style: TextStyle(color: labelColor, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ),
          trailing,
        ],
      ),
    );
  }

  Widget _errorCard() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          decoration: BoxDecoration(
            color: _kDanger.withOpacity(0.22),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.white.withOpacity(0.34)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.error_outline, color: Colors.white, size: 17),
                  SizedBox(width: 8),
                  Text('进入主页失败', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _navError ?? '',
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _kCream.withOpacity(0.92), fontSize: 11.5, height: 1.45),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _retry,
                  style: TextButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: _kOrangeLo,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                  ),
                  child: const Text('重试进入', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _footer() {
    return AnimatedBuilder(
      animation: _pulse,
      builder: (_, __) => Column(
        children: [
          Text(
            '看直播 · 弹幕 · 订阅 · 真实发送',
            style: TextStyle(color: Colors.white.withOpacity(0.72), fontSize: 11.5, letterSpacing: 0.8),
          ),
          const SizedBox(height: 6),
          Text(
            '轻触任意处跳过',
            style: TextStyle(
              color: Colors.white.withOpacity(0.40 + 0.28 * _pulse.value),
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 背景：漂移的多色橙光网格
// ─────────────────────────────────────────────────────────────────────────────
class _AuroraPainter extends CustomPainter {
  _AuroraPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final base = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [_kOrangeHi, _kOrange, _kOrangeLo],
        stops: [0.0, 0.52, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, base);

    final a = t * 2 * math.pi;
    void blob(double cx, double cy, double r, Color c, double op) {
      final center = Offset(cx * size.width, cy * size.height);
      final p = Paint()
        ..shader = RadialGradient(colors: [c.withOpacity(op), c.withOpacity(0.0)])
            .createShader(Rect.fromCircle(center: center, radius: r));
      canvas.drawCircle(center, r, p);
    }

    blob(0.22 + 0.10 * math.sin(a), 0.18 + 0.06 * math.cos(a * 0.8), size.width * 0.72, _kAmber, 0.55);
    blob(0.86 + 0.08 * math.cos(a * 1.1), 0.30 + 0.09 * math.sin(a * 0.9), size.width * 0.60, _kMagenta, 0.26);
    blob(0.50 + 0.14 * math.sin(a * 0.6 + 1.2), 0.88 + 0.05 * math.cos(a), size.width * 0.85, _kOrangeLo, 0.45);
    blob(0.10 + 0.06 * math.cos(a * 1.4), 0.72 + 0.07 * math.sin(a * 1.2), size.width * 0.45, _kCream, 0.16);
  }

  @override
  bool shouldRepaint(covariant _AuroraPainter old) => old.t != t;
}

// 静态颗粒：只画一次，零逐帧成本
class _GrainPainter extends CustomPainter {
  const _GrainPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(20261205);
    final p = Paint();
    final count = (size.width * size.height / 2600).clamp(120, 520).toInt();
    for (var i = 0; i < count; i++) {
      final x = rnd.nextDouble() * size.width;
      final y = rnd.nextDouble() * size.height;
      final light = rnd.nextBool();
      p.color = light
          ? Colors.white.withOpacity(0.05 + rnd.nextDouble() * 0.05)
          : _kInk.withOpacity(0.03 + rnd.nextDouble() * 0.04);
      canvas.drawCircle(Offset(x, y), 0.6 + rnd.nextDouble() * 0.7, p);
    }
  }

  @override
  bool shouldRepaint(covariant _GrainPainter old) => false;
}

// ─────────────────────────────────────────────────────────────────────────────
// 构建异常兜底卡片：永远给出口，不留灰屏
// ─────────────────────────────────────────────────────────────────────────────
class _BuildFailureCard extends StatelessWidget {
  const _BuildFailureCard({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFF4F5F6),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 420),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: const Color(0xFFE9EBEF)),
              boxShadow: const [BoxShadow(color: Color(0x142A1405), blurRadius: 24, offset: Offset(0, 8))],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.build_circle_outlined, color: _kOrange, size: 20),
                    SizedBox(width: 8),
                    Text('页面渲染出错',
                        style: TextStyle(color: Color(0xFF1F2329), fontSize: 16, fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  message,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFF8A9099), fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () => Get.offAll(() => const HomePage(), transition: Transition.fadeIn),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _kOrange,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                        ),
                        child: const Text('回到首页', style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Get.offAll(() => const SplashPage(), transition: Transition.fadeIn),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _kOrangeLo,
                          side: const BorderSide(color: _kOrange),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                        ),
                        child: const Text('重新启动', style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
