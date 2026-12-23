import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html_parser;

import '../models/article.dart';
import '../models/site_filter.dart';
import '../models/ucenter.dart';
import '../models/ucenter_form.dart';
import '../models/ucenter_table.dart';
import 'http_client.dart';

/// JSON 控制器的统一回包（`List.php` / `Get.php` / `userfilter_fun.php` /
/// `shezhi_fun.php` 都是 `{code, msg, …}`）。
class UcenterResult {
  final int code;
  final String message;
  final String raw;

  /// csrf 令牌失效：服务端回「网页已过期，请手动刷新整个页面！」，收藏这类
  /// 插件接口还会额外带 `csrf_expired: 1`。换新令牌重试即可，不该当成操作失败
  /// （更不该当成掉登录——两种错误码都是 `code: 1`）。
  final bool csrfExpired;

  const UcenterResult({
    required this.code,
    required this.message,
    required this.raw,
    this.csrfExpired = false,
  });

  static const UcenterResult empty = UcenterResult(
    code: -1,
    message: '',
    raw: '',
  );

  bool get ok => code == 0;

  /// 会话失效：网站用 1001 表示没登录 / 令牌过期，2026-11 起插件接口改回
  /// `code: 100`（「您的登录已到期，或已在其它地方登录」），两个都要认。
  bool get needLogin => code == 1001 || code == 100;

  factory UcenterResult.fromText(String body) {
    if (body.trim().isEmpty) return UcenterResult.empty;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return UcenterResult.empty;
      final code = decoded['code'];
      final message = decoded['msg']?.toString() ?? '';
      return UcenterResult(
        code: code is num ? code.toInt() : int.tryParse('$code') ?? -1,
        message: message,
        raw: body,
        csrfExpired:
            _isTruthyFlag(decoded['csrf_expired']) ||
            _looksLikeCsrfExpired(message),
      );
    } on FormatException {
      return UcenterResult.empty;
    }
  }
}

/// 服务端「网页已过期」的文案（用户中心是「网页已过期，请手动刷新整个页面！」，
/// 收藏接口偶尔回「网页已经过期，请重新刷新网页」），两种都要认。
bool _looksLikeCsrfExpired(String message) =>
    message.contains('网页已过期') || message.contains('网页已经过期');

bool _isTruthyFlag(Object? value) =>
    value == true || value == 1 || value == '1' || value == 'true';

/// 登录结果：`code == 1` 是出错（验证码/账号密码），`2` 是服务端要求跳转，
/// 其余视为成功（与网站 `cmd.php?act=verify` 的约定一致）。
class LoginResult {
  final bool ok;
  final String message;

  /// 服务端要求跳转的地址（`code == 2`，如需要邮箱验证）。
  final String? redirectUrl;

  const LoginResult({
    required this.ok,
    required this.message,
    this.redirectUrl,
  });

  factory LoginResult.fromText(String body) {
    if (body.trim().isEmpty) {
      return const LoginResult(ok: false, message: '登录失败，请重试');
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return const LoginResult(ok: false, message: '登录失败，请重试');
      }
      final code = decoded['code']?.toString() ?? '';
      final message = decoded['msg']?.toString() ?? '';
      if (code == '1') return LoginResult(ok: false, message: message);
      if (code == '2') {
        return LoginResult(
          ok: false,
          message: message,
          redirectUrl: decoded['href']?.toString(),
        );
      }
      return LoginResult(ok: true, message: message);
    } on FormatException {
      return const LoginResult(ok: false, message: '登录失败，请重试');
    }
  }
}

/// 今日签到状态（`Get.php act=MemTs`）。
///
/// 网站用同一个接口刷导航上的红点：`qian == 0` 表示今天还没签到、可以签。
class UcenterCheckInStatus {
  /// 今天还能签到（服务端 `qian == 0`）。
  final bool canCheckIn;

  /// 当前积分（`giod`）。
  final String points;

  const UcenterCheckInStatus({required this.canCheckIn, this.points = ''});

  /// 解析失败/不可用 → null（调用方按「不打扰」处理）。
  static UcenterCheckInStatus? fromText(String body) {
    if (body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      if (decoded['code']?.toString() != '0') return null;
      final data = decoded['data'];
      if (data is! Map) return null;
      final qian = data['qian'];
      final canCheckIn = qian is num
          ? qian.toInt() == 0
          : int.tryParse('$qian') == 0;
      return UcenterCheckInStatus(
        canCheckIn: canCheckIn,
        points: data['giod']?.toString() ?? '',
      );
    } on FormatException {
      return null;
    }
  }
}

/// 一个筛选页的接口位置。
///
/// 网站各筛选页并不是同一个接口：首页/豆瓣/微博/好单/榜单/全局(服务端)/全局(用户端)
/// 走 `userfilter_fun.php` 并用 `channel` 区分；**值得买监控词是独立端点
/// `zhidemaifilter_fun.php`，且不带 channel**（带 channel 会被服务端拒为
/// 「频道参数错误」）。2026-12 起这些频道（含榜单）都是同一套规则行表格。
class UcenterFilterTarget {
  /// `json/` 下的文件名。
  final String endpoint;

  /// 请求里的 channel；null = 该页不带这个参数。
  final String? channel;

  const UcenterFilterTarget(this.endpoint, this.channel);

  static const UcenterFilterTarget shouye = UcenterFilterTarget(
    'userfilter_fun.php',
    'shouye',
  );
  static const UcenterFilterTarget douban = UcenterFilterTarget(
    'userfilter_fun.php',
    'douban',
  );
  static const UcenterFilterTarget weibo = UcenterFilterTarget(
    'userfilter_fun.php',
    'weibo',
  );
  static const UcenterFilterTarget haodan = UcenterFilterTarget(
    'userfilter_fun.php',
    'haodan',
  );
  static const UcenterFilterTarget global = UcenterFilterTarget(
    'userfilter_fun.php',
    'global',
  );
  static const UcenterFilterTarget globalFe = UcenterFilterTarget(
    'userfilter_fun.php',
    'globallist',
  );

  /// 我的关注三个位。
  static const UcenterFilterTarget guanzhu1 = UcenterFilterTarget(
    'userfilter_fun.php',
    'guanzhu1',
  );
  static const UcenterFilterTarget guanzhu2 = UcenterFilterTarget(
    'userfilter_fun.php',
    'guanzhu2',
  );
  static const UcenterFilterTarget guanzhu3 = UcenterFilterTarget(
    'userfilter_fun.php',
    'guanzhu3',
  );

  /// 排行榜单筛选：规则行页（`userfilter_fun.php` + channel=bangdan）。
  ///
  /// 2026-12 网站改版后榜单也换成和频道筛选同一套规则行组件（UcFilterList），
  /// 不再是整表单页面。
  static const UcenterFilterTarget bangdan = UcenterFilterTarget(
    'userfilter_fun.php',
    'bangdan',
  );

  /// 值得买监控词：独立端点，无 channel。
  static const UcenterFilterTarget zhidemai = UcenterFilterTarget(
    'zhidemaifilter_fun.php',
    null,
  );

  /// 请求参数：`channel` 只在需要时带上。
  Map<String, dynamic> params({
    required String act,
    String? id,
    String? page,
    String? limit,
    bool withStatus = false,
  }) => {
    'act': act,
    if (channel != null) 'channel': channel,
    if (id != null) 'id': id,
    if (page != null) 'page': page,
    if (limit != null) 'limit': limit,
  };
}

/// 签到结果（`cmd.php?act=qiandao`）。
///
/// 「今天已经签过」服务端也回 `code: 1`（文案「你今天签过到啦！」），必须与真正的
/// 失败区分开：前者不该提示，后者才提示。
class UcenterCheckInResult {
  /// 本次签到成功（服务端 `code != 1`）。
  final bool ok;

  /// 今天已经签过了（重复签到，不算失败）。
  final bool alreadyDone;

  final String message;

  /// 签到后的积分总额（`giod`）。
  final String points;

  const UcenterCheckInResult({
    required this.ok,
    this.alreadyDone = false,
    this.message = '',
    this.points = '',
  });

  /// 真正需要提示给用户的失败：既没成功，也不是「已签过」。
  bool get failed => !ok && !alreadyDone;

  factory UcenterCheckInResult.fromText(String body) {
    if (body.trim().isEmpty) {
      return const UcenterCheckInResult(ok: false);
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return const UcenterCheckInResult(ok: false);
      }
      final code = decoded['code']?.toString() ?? '';
      final message = decoded['msg']?.toString() ?? '';
      final ok = code != '1';
      return UcenterCheckInResult(
        ok: ok,
        alreadyDone: !ok && _looksAlreadyCheckedIn(message),
        message: message,
        points: decoded['giod']?.toString() ?? '',
      );
    } on FormatException {
      return const UcenterCheckInResult(ok: false);
    }
  }
}

/// 服务端的「今天已签到」文案（线上是「你今天签过到啦！」），匹配宽松一些。
bool _looksAlreadyCheckedIn(String message) {
  if (message.isEmpty) return false;
  return message.contains('签过') ||
      message.contains('已签到') ||
      message.contains('已经签到') ||
      message.contains('重复签到');
}

/// 规则行：网站 `userfilter_fun.php act=list` 的一行。
///
/// 行的字段与筛选引擎的规则行同构（`Status`/`fanwei`/八组词/价格），直接复用
/// [FilterRule] 的解析；只有 id 是列表接口独有的。
class UcenterRuleRow {
  final String id;
  final FilterRule rule;

  const UcenterRuleRow({required this.id, required this.rule});

  factory UcenterRuleRow.fromMap(Map<String, dynamic> map) {
    final id = map['ID'] ?? map['id'] ?? '';
    return UcenterRuleRow(
      id: id.toString(),
      rule: FilterRule.fromJson(Map<String, dynamic>.from(map)),
    );
  }
}

/// 可选的预设头像（`Get.php act=UserImgList`）。
class UcenterAvatarOption {
  final String url;
  final bool selected;

  const UcenterAvatarOption({required this.url, this.selected = false});
}

/// 用户中心域的全部接口。
///
/// 网站用户中心（mochu_us 插件 + layui SPA）没有统一的 REST，接口分三处：
///  - `…/src/views/*.php`：服务端渲染的页面片段（首页统计、导航、各设置页表单）
///  - `…/json/List.php`：分页表格
///  - `…/json/Get.php`、`userfilter_fun.php`、`shezhi_fun.php`：写操作与表单
/// 都需要会话 csrf 令牌（2026-11 起由 `json/csrf.php` 单独下发，见
/// [HttpClient.fetchCsrfToken]）；令牌按会话缓存，遇到「未登录/令牌失效」会强制
/// 刷新一次再重试。
///
/// 文章页的收藏按钮（`…/function_user.php?act=addshoucang`）用的也是同一个令牌，
/// 所以也放在这里（见 [toggleCollect]）。
class UcenterService {
  final HttpClient _client = HttpClient();

  /// 令牌按会话缓存，且**跨实例共享**：用户中心各页面各自 new 一个服务，
  /// 令牌是同一个会话的东西，缓存成实例字段会导致每次进页面都多请求一次 /Ucenter。
  static String? _csrf;
  static bool _csrfLoaded = false;

  /// 登录态切换（登录/注销）后必须丢弃令牌。
  static void resetSession() {
    _csrf = null;
    _csrfLoaded = false;
  }

  Future<String> _ensureCsrf({bool forceRefresh = false}) async {
    if (!forceRefresh && _csrfLoaded && _csrf != null) return _csrf!;
    // 令牌优先问 `json/csrf.php`（网站自己也是这么取的，几十字节），拿不到再
    // 退回壳页内联那份（旧版 `basecrsfcode` / 新版 `__UC_BOOT__.csrf`）。
    var token = await _client.fetchCsrfToken();
    token ??= await _client.fetchCsrfTokenFromShell();
    if (token == null || token.isEmpty) {
      // 失效的 PHPSESSID 会让 csrf.php 拿不到可用令牌（甚至回 code 100），
      // 丢掉它让服务端重建会话后再试一次。
      await _client.dropPhpSessionCookie();
      token = await _client.fetchCsrfToken();
      token ??= await _client.fetchCsrfTokenFromShell();
    }
    if (token == null || token.isEmpty) {
      // 拿不到通常是掉登录（`csrf.php` 回 code 100），缓存也要清掉，
      // 让下次登录后的第一次调用重新取。
      _csrf = null;
      _csrfLoaded = false;
      throw Exception('无法获取用户中心令牌，请重新登录');
    }
    _csrf = token;
    _csrfLoaded = true;
    return _csrf!;
  }

  /// 带令牌的表单 POST；服务端说没登录/令牌失效就换新令牌重试一次。
  ///
  /// [send] 负责真正的请求（用户中心的 `json/` 与插件根目录下的接口路径不同，
  /// 令牌处理却完全一样），令牌由这里统一注入。
  Future<UcenterResult> _postWithToken(
    Future<String> Function(String token) send, {
    bool retryOnAuthFailure = true,
  }) async {
    final token = await _ensureCsrf();
    var result = UcenterResult.fromText(await send(token));
    if (retryOnAuthFailure && (result.needLogin || result.csrfExpired)) {
      // csrf.php 对「已失效但仍被带上的 PHPSESSID」会发一个永远验不过的令牌；
      // 先把这个会话 cookie 丢掉再换令牌，否则重试也只是同样的「网页已过期」。
      if (result.csrfExpired) await _client.dropPhpSessionCookie();
      final fresh = await _ensureCsrf(forceRefresh: true);
      result = UcenterResult.fromText(await send(fresh));
    }
    return result;
  }

  Future<UcenterResult> _postJson(
    String file, {
    required Map<String, dynamic> data,
    Map<String, dynamic>? query,
    bool retryOnAuthFailure = true,
  }) {
    return _postWithToken(
      (token) => _client.postUcenterJson(
        file,
        query: query,
        data: {...data, 'csrfToken': token},
      ),
      retryOnAuthFailure: retryOnAuthFailure,
    );
  }

  /// 插件根目录下的接口（`mochu_us/function_user.php`），令牌与用户中心共用。
  Future<UcenterResult> _postPlugin(
    String file, {
    required Map<String, dynamic> query,
    required Map<String, dynamic> data,
    bool retryOnAuthFailure = true,
  }) {
    return _postWithToken(
      (token) => _client.postMochuPlugin(
        file,
        query: query,
        data: {...data, 'csrfToken': token},
      ),
      retryOnAuthFailure: retryOnAuthFailure,
    );
  }

  // ------------------------------------------------------------------ 登录

  /// 登录页的验证码图片。
  Future<Uint8List> fetchCaptcha() => _client.fetchCaptcha();

  /// 账号密码登录（密码按网站前端约定做 MD5）。
  Future<LoginResult> login({
    required String username,
    required String password,
    required String vercode,
    bool keepLoggedIn = true,
  }) async {
    final body = await _client.login(
      username: username,
      passwordMd5: md5.convert(utf8.encode(password)).toString(),
      vercode: vercode,
      savedate: keepLoggedIn ? 30 : 1,
    );
    return LoginResult.fromText(body);
  }

  // -------------------------------------------------------------- 首页统计

  /// 用户中心首页：积分 / 收藏 / 评论统计 + 公告。
  ///
  /// 2026-11-25 网站改版后旧片段 `views/index.php` 已整体移除（302 → 404），
  /// 改由 `Get.php act=IndexBoard` 下发 JSON 看板。
  Future<UcenterHome> fetchHome() async {
    final result = await _postJson('Get.php', data: {'act': 'IndexBoard'});
    if (result.needLogin) return const UcenterHome(sessionExpired: true);
    // 成功的看板回包只有 `{"data":{…}}`，没有 code；出错时才带 code/msg，
    // 所以先看 data，再按错误处理，不能只依赖 UcenterResult.ok。
    if (result.raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(result.raw);
        if (decoded is Map) {
          final data = decoded['data'];
          if (data is Map) {
            return UcenterHome.fromBoard(
              UcenterBoard.fromJson(Map<String, dynamic>.from(data)),
            );
          }
        }
      } on FormatException {
        // 落到下面的错误处理。
      }
    }
    if (result.raw.isEmpty) return UcenterHome.empty;
    throw Exception(result.message.isEmpty ? '用户中心数据加载失败' : result.message);
  }

  /// 头像 / 昵称 / 等级标识 / 会员状态。
  ///
  /// 旧片段 `views/Nav.php` 已移除，改读壳页内联的 `window.__UC_BOOT__.user`
  /// （见 [UcenterBoot]）。未登录时壳页 302 到登录页，解析不到 boot 数据。
  Future<UcenterProfile> fetchProfile() async {
    final boot = await fetchBoot();
    final user = boot?.user;
    if (boot == null || boot.guest || user == null) {
      throw Exception(kUcenterSessionExpiredMessage);
    }
    return UcenterProfile.fromBoot(user);
  }

  /// 拉壳页的启动数据；顺带把壳页下发的 csrf 令牌写进缓存。
  Future<UcenterBoot?> fetchBoot() async {
    final html = await _client.fetchUcenterShell();
    final boot = UcenterBoot.parse(html);
    if (boot != null && !boot.guest && boot.csrf.isNotEmpty) {
      _csrf = boot.csrf;
      _csrfLoaded = true;
    }
    return boot;
  }

  // ---------------------------------------------------------------- 表格

  /// 一页分页表格数据。
  Future<UcenterTablePage> fetchTable({
    required String act,
    int page = 1,
    int limit = 20,
    Map<String, dynamic> extra = const {},
  }) async {
    final token = await _ensureCsrf();
    final body = await _client.postUcenterJson(
      'List.php',
      data: {
        'csrfToken': token,
        'act': act,
        'page': '$page',
        'limit': '$limit',
        ...extra,
      },
    );
    return UcenterTablePage.fromJson(body);
  }

  /// 拉一个服务端渲染页面片段（掉登录时抛异常，由页面统一提示）。
  Future<String> fetchViewOrThrow(String view) async {
    final html = await _client.postUcenterView(view);
    if (ucenterSessionExpired(html)) {
      throw Exception(kUcenterSessionExpiredMessage);
    }
    return html;
  }

  /// 收藏列表（原 `ApiService.fetchCollectList`，并入这里统一处理令牌与掉登录）。
  Future<({List<CollectListItem> items, int total})> fetchCollectList({
    int page = 1,
    int limit = 20,
  }) async {
    final table = await fetchTable(
      act: 'CollList',
      page: page,
      limit: limit,
      extra: const {'group': 'all'},
    );
    if (table.needLogin) {
      throw Exception(table.message.isEmpty ? '请先登录' : table.message);
    }
    final items = table.rows
        .map((row) => CollectListItem.fromApiMap(row.raw))
        .where((e) => e.collectId.isNotEmpty)
        .toList();
    return (items: items, total: table.total);
  }

  /// 取消收藏。
  Future<({bool ok, String message})> deleteCollect(String collectId) async {
    final result = await _postJson(
      'Get.php',
      data: {'act': 'CollDel', 'id': collectId},
    );
    final message = result.message.isEmpty
        ? (result.ok ? '已取消收藏' : '取消收藏失败')
        : result.message;
    return (ok: result.ok, message: message);
  }

  /// 删除自己的评论。
  Future<UcenterResult> deleteComment(String id) =>
      _postJson('Get.php', data: {'act': 'commDel', 'id': id});

  // ---------------------------------------------------------------- 收藏开关

  /// 文章页的收藏开关（`function_user.php?act=addshoucang`，网站点按钮的同一个接口）。
  ///
  /// 回包：`code: 0` 已收藏（带 `size`）、`code: 2` 已取消收藏、`code: 1` 出错
  /// （未登录 / `csrf_expired`）。**2026-11 起这个接口也校验 csrf 令牌**，缺令牌
  /// 就回「网页已过期，请手动刷新整个页面！」——App 之前「点收藏提示网页已经过期」
  /// 就是这么来的。令牌过期由 [_postWithToken] 自动刷新重试一次。
  Future<UcenterResult> toggleCollect(int articleId) => _postPlugin(
    'function_user.php',
    query: const {'act': 'addshoucang'},
    data: {'id': articleId.toString()},
  );

  /// 关闭工单。
  ///
  /// 2026-12 改版后参数名从 `id` 改成 `gid`（网站 `Gongdanlist` 页的调用）。
  Future<UcenterResult> closeTicket(String id) =>
      _postJson('Get.php', data: {'act': 'GongDanClose', 'gid': id});

  // -------------------------------------------------------------- 每日签到

  /// 签到（`cmd.php?act=qiandao`，网站点「签到」按钮的同一个接口）。
  ///
  /// 线上实测的回包：
  ///  - 成功：`{"code":0,"msg":"签到成功…奖励21积分！","giod":"709"}`
  ///  - 今天已签：`{"code":1,"msg":"你今天签过到啦！","giod":"709"}`
  ///
  /// 所以「已签过」也算失败码，要单独识别出来（见 [UcenterCheckInResult.alreadyDone]），
  /// 否则每天第二次启动都会误报签到失败。
  Future<UcenterCheckInResult> checkIn() async {
    final body = await _client.checkIn();
    return UcenterCheckInResult.fromText(body);
  }

  /// 今日签到状态（`Get.php act=MemTs`）。
  ///
  /// 注意：签到流程**不再依赖它**。这个接口要求有效的 csrfToken，令牌过期时会回
  /// `{"code":1,"msg":"网页已过期，请手动刷新整个页面！"}`，而且 `qian` 的取值方向
  /// （0 是「已签」还是「可签」）从线上脚本里判断不出来——拿它当闸门会导致该签的
  /// 时候不签。签到接口本身是幂等的（重复签回「你今天签过到啦」），直接调用更可靠。
  Future<UcenterCheckInStatus?> fetchCheckInStatus() async {
    final result = await _postJson('Get.php', data: {'act': 'MemTs'});
    if (result.needLogin || result.raw.isEmpty) return null;
    return UcenterCheckInStatus.fromText(result.raw);
  }

  // -------------------------------------------------------------- 规则行

  /// 一个筛选页的规则行（我的关注三个位、各筛选频道）。
  Future<List<UcenterRuleRow>> fetchFilterRows(
    UcenterFilterTarget target,
  ) async {
    final token = await _ensureCsrf();
    final body = await _client.postUcenterJson(
      target.endpoint,
      data: {
        'csrfToken': token,
        ...target.params(act: 'list', page: '1', limit: '100'),
      },
    );
    final result = UcenterResult.fromText(body);
    if (result.needLogin) {
      throw Exception(result.message.isEmpty ? '请先登录' : result.message);
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) return const <UcenterRuleRow>[];
    final list = decoded['data'];
    if (list is! List) return const <UcenterRuleRow>[];
    return list
        .whereType<Map>()
        .map((e) => UcenterRuleRow.fromMap(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 开关一条规则行。
  Future<UcenterResult> setFilterRowStatus({
    required UcenterFilterTarget target,
    required String id,
    required bool enabled,
  }) => _postJson(
    target.endpoint,
    data: {
      ...target.params(act: 'switchs', id: id),
      // 网站新版规则列表传 1/0（旧版布尔串也能被服务端解析，但按现行口径对齐）。
      'status': enabled ? '1' : '0',
    },
  );

  /// 删除一条规则行。
  Future<UcenterResult> deleteFilterRow({
    required UcenterFilterTarget target,
    required String id,
  }) => _postJson(
    target.endpoint,
    data: target.params(act: 'deldata', id: id),
  );

  /// 取规则编辑表单（`id` 为空表示新增）。
  ///
  /// 字段由服务端给，原生渲染后按同样的字段名回传，网站加字段也能跟上。
  /// 规则行页会在进入页面时预取一次（见 `RuleRowsPage`），所以这里也是热路径。
  Future<UcenterForm> loadFilterEditorForm(
    UcenterFilterTarget target, {
    String id = '',
  }) async {
    final result = await _postJson(
      target.endpoint,
      data: target.params(act: 'edit_html', id: id),
    );
    // 成功的回包只有 `{"html":"…"}`，没有 code；掉登录/参数错误才带 code/msg。
    var html = '';
    if (result.raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(result.raw);
        if (decoded is Map) html = decoded['html']?.toString() ?? '';
      } on FormatException {
        // 落到下面的错误处理。
      }
    }
    if (html.isEmpty) {
      if (result.needLogin) throw Exception(kUcenterSessionExpiredMessage);
      throw Exception(result.message.isEmpty ? '无法打开编辑表单' : result.message);
    }
    final form = UcenterForm.parse(html);
    // 服务端片段里的令牌是随页面下发的，保存时以当前会话令牌为准。
    final token = await _ensureCsrf();
    return form.withValues({
      'csrfToken': token,
      if (target.channel != null) 'channel': target.channel!,
    });
  }

  /// 保存规则行（字段即编辑表单回传的那些）。
  Future<UcenterResult> saveFilterRow({
    required UcenterFilterTarget target,
    required Map<String, dynamic> fields,
  }) => _postJson(
    target.endpoint,
    data: {...fields, if (target.channel != null) 'channel': target.channel!},
  );

  /// 整表单式筛选页的保存（排行榜单筛选）。
  ///
  /// 该页不是规则行表格：一张表单里放当前这套配置，提交时整表序列化
  /// （隐藏字段 act/channel/id/csrfToken 都在片段里）。保存成功后网站会再拉一次
  /// `act=list` 把新行的 id 回写进表单，避免重复提交产生多行——App 同样照做。
  Future<UcenterResult> saveFilterForm({
    required UcenterFilterTarget target,
    required Map<String, dynamic> fields,
  }) => _postJson(
    target.endpoint,
    data: {...fields, if (target.channel != null) 'channel': target.channel!},
  );

  /// 取某个整表单式筛选页的当前表单（字段与当前值都在视图片段里）。
  Future<UcenterForm> fetchFilterForm({
    required UcenterFilterTarget target,
    required String view,
  }) async {
    final html = await fetchViewOrThrow(view);
    final form = UcenterForm.parse(html);
    final token = await _ensureCsrf();
    return form.withValues({
      'csrfToken': token,
      if (target.channel != null) 'channel': target.channel!,
    });
  }

  /// 读整表单式筛选页保存后的行 id（`act=list` 的第一行），用于回写表单。
  Future<String?> fetchFilterFormRowId(UcenterFilterTarget target) async {
    try {
      final rows = await fetchFilterRows(target);
      if (rows.isEmpty) return null;
      return rows.first.id.isEmpty ? null : rows.first.id;
    } catch (_) {
      return null;
    }
  }

  // -------------------------------------------------------------- 设置表单

  /// 一次拉全所有设置项（`shezhi_fun.php?type=formget` 的 `meta`）。
  ///
  /// 2026-11-25 改版后设置页不再有 `views/Shezhi_*.php` 片段，当前值统一由
  /// 这个接口下发；键名与旧表单字段一致（`Alias`、`jiben_fanye_pc` 等）。
  Future<Map<String, dynamic>> fetchSettingsMeta() async {
    final result = await _postJson(
      'shezhi_fun.php',
      query: const {'type': 'formget'},
      data: const {},
    );
    if (result.needLogin) throw Exception(kUcenterSessionExpiredMessage);
    if (!result.ok) {
      throw Exception(result.message.isEmpty ? '设置加载失败' : result.message);
    }
    try {
      final decoded = jsonDecode(result.raw);
      if (decoded is! Map) return const <String, dynamic>{};
      final meta = decoded['meta'];
      return meta is Map
          ? Map<String, dynamic>.from(meta)
          : const <String, dynamic>{};
    } on FormatException {
      return const <String, dynamic>{};
    }
  }

  /// 取某个设置页视图片段里的当前值。
  ///
  /// 设置页没有 JSON 读接口，当前值就渲染在片段里（`value=` / `checked`）。
  Future<Map<String, String>> fetchSettingsValues({
    required String view,
    required Iterable<String> names,
  }) async {
    final meta = await fetchSettingsMeta();
    return {for (final name in names) name: meta[name]?.toString() ?? ''};
  }

  /// 保存设置页（`shezhi_fun.php?type=<filter>`）。
  Future<UcenterResult> saveSettings({
    required String type,
    required Map<String, dynamic> fields,
  }) async {
    final token = await _ensureCsrf();
    final body = await _client.postUcenterJson(
      'shezhi_fun.php',
      query: {'type': type, 'csrfToken': token},
      data: fields,
    );
    return UcenterResult.fromText(body);
  }

  /// 取某个设置页的完整表单（字段、选项、当前值都在视图片段里）。
  Future<UcenterForm> fetchSettingsForm(String view) async {
    final html = await _client.postUcenterView(view);
    if (ucenterSessionExpired(html)) {
      throw Exception(kUcenterSessionExpiredMessage);
    }
    return UcenterForm.parse(html);
  }

  // ---------------------------------------------------------------- 资料

  /// 保存基本资料（`Get.php act=postdata`）。
  Future<UcenterResult> saveProfile(Map<String, String> fields) =>
      _postJson('Get.php', data: {...fields, 'act': 'postdata'});

  /// 可选头像列表（`Get.php act=UserImgList` 返回一段 `<li><img>`）。
  Future<List<UcenterAvatarOption>> fetchAvatarOptions() async {
    final result = await _postJson('Get.php', data: {'act': 'UserImgList'});
    if (result.needLogin || result.raw.isEmpty) {
      return const <UcenterAvatarOption>[];
    }
    // 成功回包只有 `{"html":"…"}`，没有 code；不能按 UcenterResult.ok 判断。
    var html = '';
    try {
      final decoded = jsonDecode(result.raw);
      if (decoded is Map) html = decoded['html']?.toString() ?? '';
    } on FormatException {
      return const <UcenterAvatarOption>[];
    }
    final document = html_parser.parse(html);
    final options = <UcenterAvatarOption>[];
    for (final item in document.querySelectorAll('li')) {
      final src = item.querySelector('img')?.attributes['src']?.trim() ?? '';
      if (src.isEmpty) continue;
      options.add(
        UcenterAvatarOption(
          url: src,
          selected: (item.attributes['class'] ?? '').contains('on'),
        ),
      );
    }
    return options;
  }

  /// 换头像（`Get.php act=UserImgSave`）。
  Future<UcenterResult> saveAvatar(String url) =>
      _postJson('Get.php', data: {'act': 'UserImgSave', 'url': url});

  /// 重置密码（`Get.php act=newpassword`）。
  ///
  /// 2026-12 改版后改密成功网站还会再调一次 `Get.php act=getpassadmin` 刷新
  /// 会话（否则旧会话可能被注销）；这里照做，失败不影响改密结果。
  Future<UcenterResult> changePassword({
    required String oldPassword,
    required String newPassword,
    required String confirmPassword,
  }) async {
    final result = await _postJson(
      'Get.php',
      data: {
        'act': 'newpassword',
        'pass': oldPassword,
        'newpass': newPassword,
        'newpass_s': confirmPassword,
      },
    );
    if (result.ok) {
      try {
        await _postJson('Get.php', data: {'act': 'getpassadmin'});
      } catch (_) {
        // 刷新会话失败不改变改密结果。
      }
    }
    return result;
  }

  /// 绑定邮箱第一步：校验邮箱并发送 6 位验证码。
  ///
  /// 2026-11-25 起拆成两步：`bangemail_isemail` 校验邮箱 → `bangemail_pstcode`
  /// 真正发码（`code: 4044` 表示刚发过、冷却中，按成功处理）。
  Future<UcenterResult> requestBindEmail(String email) async {
    final check = await _postJson(
      'Get.php',
      data: {'act': 'bangemail_isemail', 'email': email},
    );
    if (!check.ok) return check;
    final send = await _postJson('Get.php', data: {'act': 'bangemail_pstcode'});
    return _acceptResend(send);
  }

  /// 绑定邮箱第二步：提交验证码。
  Future<UcenterResult> confirmBindEmail(String code) => _postJson(
    'Get.php',
    data: {'act': 'bangemail_vfcode', 'emailvfcode': code},
  );

  /// 解绑邮箱第一步：校验并发送验证码（`Jieemail_isemail` → `Jieemail_pstcode`）。
  Future<UcenterResult> requestUnbindEmail() async {
    final check = await _postJson('Get.php', data: {'act': 'Jieemail_isemail'});
    if (!check.ok) return check;
    final send = await _postJson('Get.php', data: {'act': 'Jieemail_pstcode'});
    return _acceptResend(send);
  }

  /// 解绑邮箱第二步：提交验证码。
  Future<UcenterResult> confirmUnbindEmail(String code) =>
      _postJson('Get.php', data: {'act': 'Jieemail_vfcode', 'code': code});

  /// `4044` = 验证码刚发过、还在冷却期，服务端视为已发送，不当失败。
  UcenterResult _acceptResend(UcenterResult result) {
    if (result.code == 4044) {
      return UcenterResult(code: 0, message: result.message, raw: result.raw);
    }
    return result;
  }

  /// 当前绑定的邮箱（`shezhi_fun.php?type=formget` 的 `Email` + `Isemail`）。
  Future<String> fetchBoundEmail() async {
    final meta = await fetchSettingsMeta();
    final verified = meta['Isemail']?.toString() == '1';
    return verified ? (meta['Email']?.toString() ?? '') : '';
  }

  /// 流水账单：积分流水（`List.php act=LiuShuiList`）+ 充值记录
  /// （`act=ChongList`）。
  ///
  /// 旧版是 `views/Liushuilist.php` 的服务端表格，2026-11-25 改版后片段移除，
  /// 改用同一套 `List.php` 接口；字段取自网站新版 `Liushuilist` 页的映射。
  Future<List<UcenterFragmentTable>> fetchSpendTables({int limit = 50}) async {
    final liushui = await fetchTable(act: 'LiuShuiList', page: 1, limit: limit);
    final chong = await fetchTable(act: 'ChongList', page: 1, limit: limit);
    if (liushui.needLogin || chong.needLogin) {
      throw Exception(kUcenterSessionExpiredMessage);
    }
    return [
      UcenterFragmentTable(
        title: '积分流水',
        headers: const ['积分', '类型', '状态', '时间', '备注', '单号'],
        rows: [
          for (final row in liushui.rows)
            [
              row.cell('Cent'),
              row.cell('Act'),
              row.cell('State'),
              row.cell('Time'),
              row.cell('Bei'),
              row.cell('Orn'),
            ],
        ],
      ),
      UcenterFragmentTable(
        title: '充值记录',
        headers: const ['金额', '单号', '状态', '备注'],
        rows: [
          for (final row in chong.rows)
            [
              row.cell('Val'),
              row.cell('Code').isEmpty ? row.cell('Ober') : row.cell('Code'),
              row.cell('State'),
              row.cell('Beis'),
            ],
        ],
      ),
    ];
  }

  /// 拉一个服务端渲染页面片段里的表格（流水账单这类没有 JSON 接口的页面）。
  Future<List<UcenterFragmentTable>> fetchFragmentTables(String view) async {
    final html = await fetchViewOrThrow(view);
    return parseFragmentTables(html);
  }

  /// 拉一个只读页面的「标签 + 值」列表（历史筛选数据）。
  Future<List<UcenterReadonlyField>> fetchReadonlyFields(String view) async {
    final html = await fetchViewOrThrow(view);
    return parseReadonlyFields(html);
  }
}
