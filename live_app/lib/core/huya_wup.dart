import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 虎牙 WUP/Tars over HTTP（cdnws.api.huya.com）
///
/// baseinfo 结构已用真实抓包逐字节校验通过：
///   Tars{0:int64 uid, 1:str guid, 2:str ua, 3:str "HUYA&ZH&2052",
///        4:str "", 5:str "", 6:zero, 7:str "", 8:str4 cookie("; " 分隔),
///        9:str traceId, 10:map{}}
/// body 内层 tReq 的 cookie 用 ";" 无空格分隔（抓包 0x744=1860 已核对）。
class HuyaWupResult {
  HuyaWupResult({
    required this.ok,
    required this.strings,
    required this.ints,
    this.error = '',
    this.byteLength = 0,
    this.variant = '',
  });
  final bool ok;
  final List<String> strings;
  final List<int> ints;
  final String error;
  final int byteLength;
  final String variant;
}

class _TarsW {
  final BytesBuilder _b = BytesBuilder();
  Uint8List take() => _b.toBytes();

  void _head(int tag, int type) {
    if (tag < 15) {
      _b.addByte((tag << 4) | type);
    } else {
      _b.addByte(0xF0 | type);
      _b.addByte(tag);
    }
  }

  void _raw(List<int> v) => _b.add(v);

  Uint8List _be(int n, int v) {
    final d = ByteData(n);
    switch (n) {
      case 1:
        d.setInt8(0, v);
        break;
      case 2:
        d.setInt16(0, v, Endian.big);
        break;
      case 4:
        d.setInt32(0, v, Endian.big);
        break;
      case 8:
        d.setInt64(0, v, Endian.big);
        break;
    }
    return d.buffer.asUint8List();
  }

  void _anyInt(int v, {bool force32 = false}) {
    if (v == 0) {
      _head(0, 12);
    } else if (!force32 && v >= -128 && v <= 127) {
      _head(0, 0);
      _raw(_be(1, v));
    } else if (!force32 && v >= -32768 && v <= 32767) {
      _head(0, 1);
      _raw(_be(2, v));
    } else {
      _head(0, 2);
      _raw(_be(4, v));
    }
  }

  void int8(int tag, int v) {
    _head(tag, 3);
    _raw(_be(8, v));
  }

  void intN(int tag, int v) {
    if (v == 0) {
      _head(tag, 12);
    } else if (v >= -128 && v <= 127) {
      _head(tag, 0);
      _raw(_be(1, v));
    } else if (v >= -32768 && v <= 32767) {
      _head(tag, 1);
      _raw(_be(2, v));
    } else {
      _head(tag, 2);
      _raw(_be(4, v));
    }
  }

  void int4Raw(int tag, int v) {
    _head(tag, 2);
    _raw(_be(4, v));
  }

  void zero(int tag) => _head(tag, 12);

  void str(int tag, String s) {
    final b = utf8.encode(s);
    if (b.length <= 255) {
      _head(tag, 6);
      _b.addByte(b.length);
    } else {
      _head(tag, 7);
      _raw(_be(4, b.length));
    }
    _raw(b);
  }

  void bytes(int tag, Uint8List payload, {bool force32Len = false}) {
    _head(tag, 13);
    _head(0, 0);
    _anyInt(payload.length, force32: force32Len);
    _raw(payload);
  }

  void emptyMap(int tag) {
    _head(tag, 8);
    _head(0, 12);
  }

  void structBegin(int tag) => _head(tag, 10);
  void structEnd() => _head(0, 11);
  void append(Uint8List other) => _raw(other);
}

class _TarsR {
  _TarsR(this.b);
  final Uint8List b;
  int i = 0;
  final List<String> strings = [];
  final List<int> ints = [];

  bool get done => i >= b.length;

  int _u8() => b[i++];

  int _int(int n) {
    final d = ByteData.sublistView(b, i, i + n);
    i += n;
    switch (n) {
      case 1:
        return d.getInt8(0);
      case 2:
        return d.getInt16(0, Endian.big);
      case 4:
        return d.getInt32(0, Endian.big);
      default:
        return d.getInt64(0, Endian.big);
    }
  }

  (int, int) _head() {
    final c = _u8();
    var tag = (c >> 4) & 0xF;
    final ty = c & 0xF;
    if (tag == 15) tag = _u8();
    return (tag, ty);
  }

  int _peekType() => b[i] & 0xF;

  int _len() {
    final (_, ty) = _head();
    switch (ty) {
      case 12:
        return 0;
      case 0:
        return _int(1);
      case 1:
        return _int(2);
      case 2:
        return _int(4);
      case 3:
        return _int(8);
      default:
        throw const FormatException('len type');
    }
  }

  void _str(int n) {
    if (n < 0 || i + n > b.length) throw const FormatException('str');
    final s = utf8.decode(Uint8List.sublistView(b, i, i + n), allowMalformed: true);
    i += n;
    if (s.isNotEmpty) strings.add(s);
  }

  void _value(int ty, int depth) {
    if (depth > 24) throw const FormatException('deep');
    switch (ty) {
      case 12:
      case 14:
      case 15:
        return;
      case 0:
        ints.add(_int(1));
        return;
      case 1:
        ints.add(_int(2));
        return;
      case 2:
        ints.add(_int(4));
        return;
      case 3:
        ints.add(_int(8));
        return;
      case 4:
        i += 4;
        return;
      case 5:
        i += 8;
        return;
      case 6:
        _str(_u8());
        return;
      case 7:
        final n = _int(4);
        if (n < 0 || n > 4 * 1024 * 1024) throw const FormatException('str4');
        _str(n);
        return;
      case 13:
        _head();
        final n = _len();
        if (n < 0 || i + n > b.length) throw const FormatException('bytes');
        final inner = Uint8List.sublistView(b, i, i + n);
        i += n;
        try {
          final r = _TarsR(inner);
          r.walk();
          strings.addAll(r.strings);
          ints.addAll(r.ints);
        } catch (_) {}
        return;
      case 8:
        final n = _len();
        for (var k = 0; k < n; k++) {
          final (_, kt) = _head();
          _value(kt, depth + 1);
          final (_, vt) = _head();
          _value(vt, depth + 1);
        }
        return;
      case 9:
        final n = _len();
        for (var k = 0; k < n; k++) {
          final (_, vt) = _head();
          _value(vt, depth + 1);
        }
        return;
      case 10:
        while (!done) {
          if (_peekType() == 11) {
            _head();
            break;
          }
          final (_, vt) = _head();
          _value(vt, depth + 1);
        }
        return;
      default:
        throw FormatException('type $ty');
    }
  }

  void walk() {
    while (!done) {
      final (_, ty) = _head();
      _value(ty, 0);
    }
  }
}

List<String> _harvest(Uint8List b) {
  final out = <String>[];
  for (var p = 0; p + 2 < b.length; p++) {
    if ((b[p] & 0x0F) != 6) continue;
    final n = b[p + 1];
    if (n < 3 || n > 200 || p + 2 + n > b.length) continue;
    final seg = Uint8List.sublistView(b, p + 2, p + 2 + n);
    var ok = true;
    for (final x in seg) {
      if (x < 0x20 && x != 0x09) {
        ok = false;
        break;
      }
    }
    if (!ok) continue;
    final s = utf8.decode(seg, allowMalformed: true);
    if (s.length == n && !s.contains('\uFFFD')) out.add(s);
  }
  return out;
}

class HuyaWup {
  static int _reqId = 1;
  static final Random _rnd = Random();

  static String _hex(int n) {
    const cs = '0123456789abcdef';
    return List.generate(n, (_) => cs[_rnd.nextInt(16)]).join();
  }

  static String guidFrom(String cookie) {
    final m = RegExp(r'(?:^|;\s*)guid=([0-9a-fA-F]{32})').firstMatch(cookie);
    return m?.group(1) ?? _hex(32);
  }

  static int uidFrom(String cookie) {
    for (final k in const ['udb_uid', 'yyuid', 'uid']) {
      final m = RegExp('(?:^|;\\s*)$k=([0-9]+)').firstMatch(cookie);
      if (m != null) {
        final v = int.tryParse(m.group(1)!) ?? 0;
        if (v > 0) return v;
      }
    }
    return 0;
  }

  static Uint8List _baseInfo({
    required int uid,
    required String guid,
    required String ua,
    required String cookie,
    required String traceId,
  }) {
    final w = _TarsW();
    w.int8(0, uid);
    w.str(1, guid);
    w.str(2, ua);
    w.str(3, 'HUYA&ZH&2052');
    w.str(4, '');
    w.str(5, '');
    w.zero(6);
    w.str(7, '');
    w.str(8, cookie.replaceAll(';', '; ').replaceAll(';  ', '; '));
    w.str(9, traceId);
    w.emptyMap(10);
    return w.take();
  }

  static Uint8List _body({
    required String servant,
    required String func,
    required String reqName,
    required int uid,
    required String guid,
    required String ua,
    required String cookie,
    required bool wide,
  }) {
    final inner = _TarsW();
    inner.int8(0, uid);
    inner.str(1, guid);
    inner.str(2, ua);
    inner.str(4, cookie.replaceAll('; ', ';'));
    inner.zero(6);
    inner.str(7, '');
    inner.structEnd();

    final buf = _TarsW();
    buf.structBegin(0);
    buf.str(0, reqName);
    buf.structBegin(1);
    buf.append(inner.take());
    buf.structEnd();

    final w = _TarsW();
    w.intN(1, 3);
    w.intN(2, 0);
    if (wide) {
      w.int4Raw(3, 0);
      w.int4Raw(4, _reqId++);
    } else {
      w.intN(3, 0);
      w.intN(4, _reqId++);
    }
    w.str(5, servant);
    w.str(6, func);
    w.bytes(7, buf.take(), force32Len: wide);
    w.intN(8, 0);
    w.emptyMap(9);
    w.emptyMap(10);
    return w.take();
  }

  static Future<HuyaWupResult> call({
    required String servant,
    required String func,
    required String cookie,
    String reqName = 'tReq',
    String ua = 'webh5&0.1.0&websocket',
    String origin = 'https://i.huya.com',
    String referer = 'https://i.huya.com/',
  }) async {
    final uid = uidFrom(cookie);
    if (uid <= 0) {
      return HuyaWupResult(ok: false, strings: const [], ints: const [], error: 'Cookie 无 uid');
    }
    final guid = guidFrom(cookie);
    String lastErr = '';

    for (final wide in const [false, true]) {
      final traceId = '${_hex(16)}:${_hex(16)}:0:0';
      final bi = base64.encode(_baseInfo(
        uid: uid, guid: guid, ua: ua, cookie: cookie, traceId: traceId,
      ));
      final body = _body(
        servant: servant, func: func, reqName: reqName,
        uid: uid, guid: guid, ua: ua, cookie: cookie, wide: wide,
      );
      final ts = DateTime.now().millisecondsSinceEpoch;
      final url =
          'https://cdnws.api.huya.com/?baseinfo=${Uri.encodeQueryComponent(bi)}&timestamp=$ts';

      final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      try {
        final req = await client.postUrl(Uri.parse(url)).timeout(const Duration(seconds: 9));
        req.headers.set('User-Agent',
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36');
        req.headers.set('Accept', '*/*');
        req.headers.set('Accept-Language', 'zh-CN,zh;q=0.9');
        req.headers.set('Origin', origin);
        req.headers.set('Referer', referer);
        req.contentLength = body.length;
        req.add(body);
        final resp = await req.close().timeout(const Duration(seconds: 10));
        if (resp.statusCode != 200) {
          lastErr = 'HTTP ${resp.statusCode}';
          continue;
        }
        final chunks = <int>[];
        await for (final c in resp.timeout(const Duration(seconds: 12))) {
          chunks.addAll(c);
          if (chunks.length > 2 * 1024 * 1024) break;
        }
        final bytes = Uint8List.fromList(chunks);
        if (bytes.isEmpty) {
          lastErr = '空响应';
          continue;
        }
        final r = _TarsR(bytes);
        try {
          r.walk();
        } catch (_) {}
        var strings = r.strings;
        if (strings.length < 2) {
          final h = _harvest(bytes);
          if (h.length > strings.length) strings = h;
        }
        if (strings.isNotEmpty) {
          return HuyaWupResult(
            ok: true,
            strings: strings,
            ints: r.ints,
            byteLength: bytes.length,
            variant: wide ? 'wide' : 'compact',
          );
        }
        lastErr = '${bytes.length} 字节但无字符串';
      } catch (e) {
        lastErr = '$e';
      } finally {
        client.close(force: true);
      }
    }
    return HuyaWupResult(ok: false, strings: const [], ints: const [], error: lastErr);
  }
}

class HuyaBaseInfo {
  HuyaBaseInfo({
    this.nick = '',
    this.avatar = '',
    this.hyId = '',
    this.diag = '',
    this.raw = const [],
  });
  final String nick;
  final String avatar;
  final String hyId;
  final String diag;
  final List<String> raw;
  bool get useful => nick.isNotEmpty || avatar.isNotEmpty;
}

class HuyaProfileApi {
  static const Set<String> _proto = {
    'webLiveUI', 'getWebUserBaseInfo', 'tReq', 'tRsp',
    'wupu', 'getUserLevelPrivilegePage', 'HUYA', 'ZH', '2052',
  };

  static bool _isProto(String s) =>
      _proto.contains(s) ||
      s.startsWith('webh5&') ||
      RegExp(r'^[0-9a-fA-F]{16,}(:[0-9a-fA-F]{16})*(:0:0)?$').hasMatch(s);

  /// 抓包验证的顺序：… avatar → nick → hy_xxx
  /// 所以昵称 = hyId 前一个非 URL 字符串（唯一可靠规则）
  static Future<HuyaBaseInfo> baseInfo(String cookie) async {
    final r = await HuyaWup.call(
      servant: 'webLiveUI',
      func: 'getWebUserBaseInfo',
      cookie: cookie,
      ua: 'webh5&0.1.0&websocket',
      origin: 'https://i.huya.com',
      referer: 'https://i.huya.com/',
    );
    if (!r.ok) {
      return HuyaBaseInfo(diag: '✗ getWebUserBaseInfo — ${r.error}');
    }

    final s = r.strings;
    String avatar = '';
    String hyId = '';
    var hyIdx = -1;
    for (var k = 0; k < s.length; k++) {
      if (avatar.isEmpty && s[k].startsWith('http') && s[k].contains('/avatar/')) {
        avatar = s[k];
      }
      if (hyIdx < 0 && RegExp(r'^hy_\d+$').hasMatch(s[k])) {
        hyId = s[k];
        hyIdx = k;
      }
    }

    String nick = '';
    if (hyIdx > 0) {
      for (var k = hyIdx - 1; k >= 0 && k >= hyIdx - 3; k--) {
        final v = s[k];
        if (v.startsWith('http') || _isProto(v) || v.contains('=') || v.contains(';')) continue;
        if (v.length > 32) continue;
        nick = v;
        break;
      }
    }

    final hits = <String>[
      if (nick.isNotEmpty) '昵称',
      if (avatar.isNotEmpty) '头像',
      if (hyId.isNotEmpty) '虎牙号',
    ];
    return HuyaBaseInfo(
      nick: nick,
      avatar: avatar,
      hyId: hyId,
      raw: s,
      diag: hits.isEmpty
          ? '· getWebUserBaseInfo(${r.variant}) ${r.byteLength}B — 未命中\n  字段: ${s.take(14).join(" | ")}'
          : '✓ getWebUserBaseInfo(${r.variant}) — 命中 ${hits.join("/")}\n  昵称="$nick"  虎牙号=$hyId',
    );
  }

  /// 等级：只认明确文本；数值候选必须唯一且在 1–120，否则留空不猜
  static Future<(String, String)> level(String cookie) async {
    final r = await HuyaWup.call(
      servant: 'wupu',
      func: 'getUserLevelPrivilegePage',
      cookie: cookie,
      ua: 'webh5&1.0.0&huya',
      origin: 'https://hd.huya.com',
      referer: 'https://hd.huya.com/web/icenter-userlevel/index.html',
    );
    if (!r.ok) return ('', '✗ getUserLevelPrivilegePage — ${r.error}');

    for (final s in r.strings) {
      final m = RegExp(r'(?:Lv\.?|等级)\s*(\d{1,3})').firstMatch(s);
      if (m != null) {
        final n = int.tryParse(m.group(1)!) ?? 0;
        if (n > 0 && n <= 120) return (m.group(1)!, '✓ 等级来自文本 "$s"');
      }
    }
    final cands = r.ints.where((v) => v > 0 && v <= 120).toSet().toList();
    if (cands.length == 1) {
      return ('${cands.first}', '✓ 等级唯一候选 ${cands.first}');
    }
    return (
      '',
      cands.isEmpty
          ? '· getUserLevelPrivilegePage ${r.byteLength}B — 无 1–120 候选（原始整数 ${r.ints.take(16).join(",")}）'
          : '· 等级候选不唯一（${cands.join(",")}），不猜，可手动填写',
    );
  }
}
