import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:live_app/core/auth_state.dart';

import '../home/home_page.dart'; // kBg / kCard / kText / kSub / kLine / kAccent

/// Cookie 体检：解析字段、识别登录票据、找出截断碎片
///
/// ⚠️ HuyaLoginManager.isLoggedIn 只判断 cookie 非空，
///    所以本体检是唯一能挡住"统计 cookie / 截断 cookie"的防线。
class _CookieAudit {
  _CookieAudit(String raw) {
    for (final part in raw.split(';')) {
      final s = part.trim();
      if (s.isEmpty) continue;
      final i = s.indexOf('=');
      if (i <= 0) {
        broken.add(s); // 形如 "wtUm7TP" —— 从中间截断的碎片
        continue;
      }
      fields[s.substring(0, i).trim()] = s.substring(i + 1).trim();
    }
  }

  final Map<String, String> fields = {};
  final List<String> broken = [];

  /// web 端真正的登录票据（web 没有 udb_ltoken，用 biztoken + cred）
  static const List<String> authKeys = [
    'udb_biztoken',
    'udb_cred',
    'udb_ltoken',
    'udb_passdata',
    'udb_accdata',
  ];
  static const List<String> uidKeys = [
    'udb_uid',
    'yyuid',
    'uid',
    'username',
    'udb_other',
  ];
  static const List<String> trackerPrefixes = [
    'Hm_lvt_',
    'Hm_lpvt_',
    'HMACCOUNT',
    '__yamid',
    '__yasmid',
    '__yaoldyyuid',
    '_yasids',
    '_qimei',
    'huya_flash_rep_cnt',
    'huya_web_rep_cnt',
    'game_did',
    'guid',
    'hdid',
  ];

  List<String> get foundAuth => authKeys.where(fields.containsKey).toList();
  List<String> get foundUid => uidKeys.where(fields.containsKey).toList();
  bool get hasAuth => foundAuth.isNotEmpty;
  bool get hasUid => foundUid.isNotEmpty;
  bool get ok => hasAuth && hasUid;

  int get trackerCount =>
      fields.keys.where((k) => trackerPrefixes.any((p) => k.startsWith(p))).length;
  bool get trackerOnly => fields.isNotEmpty && !hasAuth && trackerCount > 0;

  List<String> get missing => [
        if (!hasAuth) 'udb_biztoken / udb_cred（登录票据）',
        if (!hasUid) 'udb_uid / yyuid（用户标识）',
      ];
}

class HuyaLoginPage extends StatefulWidget {
  const HuyaLoginPage({super.key});
  @override
  State<HuyaLoginPage> createState() => _HuyaLoginPageState();
}

class _HuyaLoginPageState extends State<HuyaLoginPage> {
  final TextEditingController _ctrl = TextEditingController();
  bool _saving = false;
  bool _showGuide = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTextChanged);
    _ctrl.dispose();
    super.dispose();
  }

  _CookieAudit get _audit => _CookieAudit(_ctrl.text.trim());

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text?.trim() ?? '';
    if (t.isEmpty) {
      _tip('剪贴板是空的');
      return;
    }
    _ctrl.text = t;
    _ctrl.selection = TextSelection.collapsed(offset: t.length);
    setState(() {});
    final a = _audit;
    _tip(a.ok ? '已粘贴 ${t.length} 字符，票据齐全 ✓' : '已粘贴 ${t.length} 字符，但缺少登录票据');
  }

  Future<void> _save() async {
    final raw = _ctrl.text.trim();
    if (raw.isEmpty) {
      _tip('请先粘贴 Cookie');
      return;
    }
    final a = _audit;
    // ★ 三道前置闸门：不合格直接点名，不浪费一次保存
    if (a.trackerOnly) {
      _tip('这串只有统计 / 埋点 Cookie，请复制 www.huya.com 主文档请求的 Cookie');
      setState(() => _showGuide = true);
      return;
    }
    if (!a.hasAuth) {
      _tip('缺少 udb_biztoken / udb_cred，说明该请求未携带登录态');
      setState(() => _showGuide = true);
      return;
    }
    if (!a.hasUid) {
      _tip('缺少 udb_uid / yyuid，Cookie 可能被截断，请用右键 Copy value');
      setState(() => _showGuide = true);
      return;
    }

    setState(() => _saving = true);
    bool ok = false;
    try {
      ok = await AuthState.to.save(raw);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Get.snackbar('登录成功', 'Cookie 已保存，登录态即时生效',
          snackPosition: SnackPosition.BOTTOM);
      Get.back(); // 首页 Obx 立即变「已登录」
    } else {
      _tip('保存失败，请重试');
    }
  }

  Future<void> _logout() async {
    await AuthState.to.logout();
    if (!mounted) return;
    setState(() {});
    Get.snackbar('已退出', '登录态已清除', snackPosition: SnackPosition.BOTTOM);
  }

  void _tip(String msg) {
    Get.snackbar('提示', msg,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 3));
  }

  @override
  Widget build(BuildContext context) {
    final raw = _ctrl.text.trim();
    final a = _audit;
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        backgroundColor: kBg,
        elevation: 0,
        title: const Text('虎牙账号',
            style: TextStyle(color: kText, fontSize: 17, fontWeight: FontWeight.w700)),
        iconTheme: const IconThemeData(color: kText),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          _statusCard(),
          const SizedBox(height: 18),
          const Text('粘贴 Cookie 登录',
              style: TextStyle(color: kText, fontSize: 15, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          const Text(
            '浏览器登录 huya.com → F12 → Network → 选 Type=document 的 www.huya.com 请求 '
            '→ Request Headers → Cookie → 右键 Copy value',
            style: TextStyle(color: kSub, fontSize: 12, height: 1.5),
          ),
          const SizedBox(height: 12),
          GlassTextField(
            controller: _ctrl,
            placeholder: '粘贴完整 Cookie…',
            maxLines: 8,
            minLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            textStyle: const TextStyle(color: kText, fontSize: 12.5, height: 1.5),
            placeholderStyle: const TextStyle(color: Color(0xFFA6ADB5), fontSize: 13),
            padding: const EdgeInsets.all(12),
            shape: const LiquidRoundedRectangle(borderRadius: 16),
            surfaceStyle: GlassSurfaceStyle.solid,
            color: kCard,
          ),
          const SizedBox(height: 10),
          Row(children: [
            _miniBtn(Icons.content_paste_go, '从剪贴板粘贴', _paste),
            const SizedBox(width: 8),
            _miniBtn(Icons.delete_sweep_outlined, '清空', () {
              _ctrl.clear();
              setState(() {});
            }),
            const Spacer(),
            Text('${raw.length} 字符 · ${a.fields.length} 字段',
                style: const TextStyle(color: kSub, fontSize: 11)),
          ]),
          if (raw.isNotEmpty) ...[
            const SizedBox(height: 12),
            _auditCard(a),
          ],
          const SizedBox(height: 16),
          GlassButton.custom(
            onTap: () { if (!_saving) _save(); }, // 非空闭包 + 内部守卫
            height: 48,
            shape: const LiquidRoundedRectangle(borderRadius: 999),
            useOwnLayer: true,
            quality: GlassQuality.premium,
            settings: LiquidGlassSettings(
              glassColor: const Color(0xE6FF8800),
              thickness: 24,
              blur: 2,
              bodyMode: GlassBodyMode.clear,
            ),
            child: Center(
              child: _saving
                  ? const SizedBox(
                      width: 20, height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('保存登录信息',
                      style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
            ),
          ),
          const SizedBox(height: 14),
          GestureDetector(
            onTap: () => setState(() => _showGuide = !_showGuide),
            behavior: HitTestBehavior.opaque,
            child: Row(children: [
              Icon(_showGuide ? Icons.expand_less : Icons.expand_more, color: kAccent, size: 18),
              const SizedBox(width: 4),
              const Text('取 Cookie 的正确姿势 / 自检清单',
                  style: TextStyle(color: kAccent, fontSize: 13, fontWeight: FontWeight.w700)),
            ]),
          ),
          if (_showGuide) ...[const SizedBox(height: 10), _guide()],
        ],
      ),
    );
  }

  Widget _statusCard() {
    return Obx(() {
      final logged = AuthState.to.loggedIn.value;
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: kCard, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
        child: Row(children: [
          Icon(logged ? Icons.verified_user : Icons.login,
              color: logged ? const Color(0xFF3E9E4C) : kSub, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(logged ? '当前已登录' : '当前未登录',
                style: TextStyle(
                    color: logged ? const Color(0xFF3E9E4C) : kSub,
                    fontSize: 14, fontWeight: FontWeight.w700)),
          ),
          if (logged)
            GlassButton.custom(
              onTap: _logout,
              height: 34,
              shape: const LiquidRoundedRectangle(borderRadius: 999),
              settings: LiquidGlassSettings(
                  glassColor: const Color(0x33E5484D),
                  thickness: 16, blur: 2, bodyMode: GlassBodyMode.clear),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14),
                child: Text('退出',
                    style: TextStyle(color: Color(0xFFE5484D), fontSize: 12, fontWeight: FontWeight.w800)),
              ),
            ),
        ]),
      );
    });
  }

  Widget _auditCard(_CookieAudit a) {
    final Color tint = a.ok
        ? const Color(0xFF3E9E4C)
        : (a.hasAuth ? const Color(0xFFE09300) : const Color(0xFFE5484D));
    final String headline = a.ok
        ? '体检通过：登录票据齐全'
        : (a.trackerOnly
            ? '只检测到统计 / 埋点 Cookie'
            : (a.hasAuth ? '有票据但缺用户标识' : '未检测到任何登录票据'));
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tint.withOpacity(0.07),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tint.withOpacity(0.45)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(a.ok ? Icons.check_circle : Icons.error_outline, color: tint, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(headline,
                style: TextStyle(color: tint, fontSize: 13.5, fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 10),
        _kv('登录票据', a.foundAuth.isEmpty ? '无' : a.foundAuth.join(', ')),
        _kv('用户标识', a.foundUid.isEmpty ? '无' : a.foundUid.join(', ')),
        if (a.trackerCount > 0)
          _kv('统计/埋点字段', '${a.trackerCount} 个（Hm_* / _qimei / *_rep_cnt 等，与登录无关）'),
        if (a.broken.isNotEmpty)
          _kv('疑似截断碎片',
              '${a.broken.first}${a.broken.length > 1 ? " 等 ${a.broken.length} 处" : ""}（缺少 =）'),
        if (a.missing.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('缺少：${a.missing.join("；")}',
              style: TextStyle(color: tint, fontSize: 12, height: 1.5, fontWeight: FontWeight.w600)),
        ],
      ]),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 92, child: Text(k, style: const TextStyle(color: kSub, fontSize: 11.5))),
          Expanded(child: Text(v, style: const TextStyle(color: kText, fontSize: 11.5, height: 1.45))),
        ]),
      );

  Widget _guide() {
    const steps = [
      '① 浏览器打开 www.huya.com，确认右上角已是你的头像（真的登录了）',
      '② F12 → Network → 勾 Preserve log → 刷新页面',
      '③ 找 Type = document、Name = www.huya.com（或房间号）的那条请求',
      '④ 不要选 hm.baidu.com / 统计打点请求 —— 它们只带 Hm_* 埋点',
      '⑤ Headers → Request Headers → Cookie → 右键 Copy value（别手动拖选，会截断）',
      '⑥ 粘进来通常 800~2000+ 字符，能搜到 udb_biztoken= 和 yyuid=',
    ];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: kCard, borderRadius: BorderRadius.circular(16), border: Border.all(color: kLine)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final s in steps)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(s, style: const TextStyle(color: kText, fontSize: 12, height: 1.5)),
          ),
        const SizedBox(height: 8),
        const Text('必须出现：udb_biztoken / udb_cred / udb_uid（或 yyuid）',
            style: TextStyle(color: kAccent, fontSize: 12, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('无关字段：Hm_lvt / Hm_lpvt / __yamid / _qimei / _yasids / huya_*_rep_cnt',
            style: TextStyle(color: kSub, fontSize: 11.5, height: 1.45)),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
              color: const Color(0x14E09300), borderRadius: BorderRadius.circular(10)),
          child: const Text(
            '注意：底层只校验「Cookie 非空」，任何文本都会被当成已登录。'
            '所以体检卡是唯一防线 —— 变绿再保存，否则发弹幕时才会失败。',
            style: TextStyle(color: Color(0xFF8A5A00), fontSize: 11.5, height: 1.5),
          ),
        ),
      ]),
    );
  }

  Widget _miniBtn(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
            color: kCard, borderRadius: BorderRadius.circular(999), border: Border.all(color: kLine)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: kAccent),
          const SizedBox(width: 5),
          Text(label, style: const TextStyle(color: kText, fontSize: 12, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}
