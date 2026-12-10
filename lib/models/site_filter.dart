import 'dart:convert';

import 'article.dart';

/// 网站（new.xianbao.fun）列表筛选引擎的 Dart 移植。
///
/// 网站 2026-09 把筛选重做成三层，全部在浏览器里跑（旧协议是
/// `listfilter(xindata, 11个字符串)`，已随改版下线）：
///
/// 1. **全局筛选** `window.xb_global_filter`（Ucenter「全局筛选」/「全局列表筛选」），
///    按行上的 `fanwei` 范围 token 分板块生效，主列表与推送共用；
/// 2. **页面级筛选** `window.xb_config`（各分类页/频道页/关注页自己的规则行），
///    两条判定口径：主列表与推送走 `xb_listfilter`（关注/频道/值得买三分支），
///    首页推送守卫 `xb_json_guard` 走 `xb_rows_pass`（屏蔽词全局否决 + 正向行 OR）；
/// 3. **召回守卫** `window.xb_guanzhu_recall`，只有「我的关注」页的推送条目要用。
///
/// 20261001 起网站又调了三处，移植时必须跟上：
///
/// - 规则行的价格区间从「只有推送路径校验」改成**两条路径都校验**（`xb_row_pass`
///   统一带价格；主列表条目无 `data-price` 时由 meta.php 的价格提取 IIFE 从标题
///   补齐，见 [priceFromTitle]）；
/// - 推送的全局筛选范围由页面自己声明（`xb_global_jsonfilter(xindata, [...])`），
///   首页是 `["推送","主列表","首页"]`，分类页/频道页/关注页是空（只有 `fanwei`
///   留空的行生效——服务端占位没替换，前台就按空 token 跑）；
/// - 首页推送多了一道 `xb_json_guard`（`xb_config` 行按 `xb_rows_pass` 判定）。
///
/// 判定语义逐条对齐线上 `theme/xianbao_theme/script/app/{list,core}.js` 与
/// `script/meta.php`：
///
/// - 关键词先按 `#` / `|` / `<br>` / 换行分组，组内再按空白拆词：
///   **组内是「且」、组间是「或」**，大小写不敏感（2026-11 起网站如此；
///   旧版是逐词 OR + 大小写敏感）。词内 `.` `?` 等符号按普通字符处理；
/// - 规则行内每组字段是「关键词(gjc) 空或命中 **且** 屏蔽词(pbc) 空或不命中」；
/// - 行与行之间 **OR**：任一行通过即保留，全空行直通；
/// - `li.article-list.top` 置顶条目豁免主列表的两种筛选（网站两个入口都跳过）。
///
/// 2026-12 又跟进了一批站点改动：
///
/// - 推送的 `catename` 升级成「频道-顶层-商城」，旧三段串在 `catename_legacy`；
///   站点自己的分类/范围判定一律回退 legacy，[ArticleListItem.fromPushMap] 同步；
/// - 规则行新增 `title_scope`（`all`/`split`）与「标题:」「内容:」前缀，
///   标题/内容分开匹配；`mall_gjc`/`mall_pbc` 在两条路径都生效；
/// - 分类规则支持新内容词表 `xb_uc_tax_map`（`data-cate`/`data-subcate` 令牌）
///   与范围别名 `xb_uc_tax_scope_map`；
/// - 平台条目除了值得买 `smzdm`，还有慢慢买 `manmanmai`，都走同一套平台分支；
/// - 平台推送没有 `datetime`/`shorttime`，只有 `posttime`（秒级时间戳）。

/// 换行/分隔符拆词用的分割符，与网站的 `xb_kwHit` 拆分规则一致。
final RegExp _wordSplitter = RegExp(r'\||#|<br>|\r\n|\r|\n');

/// 组内空白分隔（网站 2026-11 起「组内空格 = 同时含」）。
final RegExp _spaceSplitter = RegExp(r'[\s\u3000\u00A0]+');

/// 价格提取用的正则，与 meta.php 的价格提取 IIFE 完全一致：
/// 标题里的 `¥12.5` / `12.5元` 都算价格（主列表条目没有 `data-price` 时用它补齐）。
final RegExp _titlePrice = RegExp(
  r'[¥￥]\s*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?)\s*元',
);

/// `xb_config` 的 JS 对象字面量字段（值可能是引号串、数字或裸变量）。
final RegExp _configField = RegExp(
  r'''([A-Za-z_$][A-Za-z0-9_$]*)\s*:\s*(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)'|([^,}]*))''',
);

final RegExp _statusField = RegExp(r'(^|[,{[])\s*"?Status"?\s*:');

/// 拆词结果缓存（网站同样缓存，避免逐条重复 split）。
final Map<String, List<String>> _wordCache = <String, List<String>>{};
const int _wordCacheLimit = 256;

/// 网站 2026-11 起的拆词口径：先按 `#` / `|` / `<br>` / 换行分组，
/// 组内再按空白拆词——**组内是「且」、组间是「或」**，且大小写不敏感。
/// （旧版是逐词 OR + 大小写敏感，和现在的网站对不上。）
final Map<String, List<List<String>>> _groupCache =
    <String, List<List<String>>>{};
const int _groupCacheLimit = 256;

List<List<String>> keywordGroups(String pattern) {
  if (pattern.isEmpty) return const <List<String>>[];
  final cached = _groupCache[pattern];
  if (cached != null) return cached;
  final groups = <List<String>>[];
  for (final part in pattern.split(_wordSplitter)) {
    final words = <String>[];
    for (final word in part.split(_spaceSplitter)) {
      final trimmed = word.trim();
      if (trimmed.isNotEmpty) words.add(trimmed.toLowerCase());
    }
    if (words.isNotEmpty) groups.add(words);
  }
  if (_groupCache.length >= _groupCacheLimit) _groupCache.clear();
  _groupCache[pattern] = groups;
  return groups;
}

/// 站点 2026-12 的内容分类词表（`window.xb_uc_tax_map`）与范围别名
/// （`window.xb_uc_tax_scope_map`）。网站把「食品饮料」这类标签当作分类规则的
/// 一等公民，条目本体只带 `data-cate`/`data-subcate` 令牌；这里照抄同一套词典。
class _TaxEntry {
  final String? main;
  final bool mainIsSub;
  final List<String> names;

  const _TaxEntry({this.main, this.mainIsSub = false, this.names = const []});
}

class XbTaxonomy {
  static Map<String, _TaxEntry> _entries = const {};
  static Map<String, String> _scopes = const {};

  static void load(Map<String, dynamic>? map, Map<String, dynamic>? scopeMap) {
    final entries = <String, _TaxEntry>{};
    if (map != null) {
      for (final entry in map.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final main = value['t']?.toString().trim();
        final sub = value['s'];
        final names = value['n'] is List
            ? (value['n'] as List)
                  .map((e) => e?.toString().trim() ?? '')
                  .where((e) => e.isNotEmpty)
                  .toList()
            : const <String>[];
        entries[entry.key] = _TaxEntry(
          main: main == null || main.isEmpty
              ? (sub is String && sub.trim().isNotEmpty ? sub.trim() : null)
              : main,
          mainIsSub: (main == null || main.isEmpty) && sub != null,
          names: names,
        );
      }
    }
    _entries = entries;
    _scopes = <String, String>{
      if (scopeMap != null)
        for (final entry in scopeMap.entries)
          if (entry.value != null) entry.key: entry.value.toString(),
    };
  }

  static bool get isEmpty => _entries.isEmpty;

  static String scopeToken(String value) => _scopes[value] ?? value;

  static List<String> tokens(String value) => value
      .split(RegExp(r'[|,，\s]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  /// `xb_uc_tax_has`：规则里是否出现词典中的令牌/标签。
  static bool containsToken(String pattern) {
    if (pattern.isEmpty || _entries.isEmpty) return false;
    for (final group in pattern.split(RegExp(r'\||#|\r\n|\r|\n'))) {
      for (final word in group.split(_spaceSplitter)) {
        for (final part in word.split(RegExp(r'[/／]'))) {
          if (_entries.containsKey(part.trim())) return true;
        }
      }
    }
    return false;
  }

  static bool _partHit(
    String part,
    List<String> tokens,
    List<String> subTokens,
    String text,
  ) {
    final key = part.trim();
    if (key.isEmpty) return false;
    final entry = _entries[key];
    final needle = key.toLowerCase();
    final haystack = text.toLowerCase();
    if (entry == null) return haystack.contains(needle);
    final hasTokens = tokens.isNotEmpty || subTokens.isNotEmpty;
    final main = entry.main;
    if (main != null) {
      final bucket = entry.mainIsSub ? subTokens : tokens;
      if (bucket.contains(main)) return true;
      if (!hasTokens) {
        for (final name in entry.names) {
          if (haystack.contains(name.toLowerCase())) return true;
        }
      }
      return false;
    }
    if (!hasTokens) {
      for (final name in entry.names) {
        if (haystack.contains(name.toLowerCase())) return true;
      }
    }
    return false;
  }

  /// `xb_uc_tax_field_hit`：组内「且」、组间「或」，/ 分隔同义写法。
  static bool fieldHit(
    String pattern,
    List<String> tokens,
    List<String> subTokens,
    String text,
  ) {
    for (final group in pattern.split(RegExp(r'\||#|\r\n|\r|\n'))) {
      final words = group
          .split(_spaceSplitter)
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (words.isEmpty) continue;
      var all = true;
      for (final word in words) {
        var partOk = false;
        for (final part in word.split(RegExp(r'[/／]'))) {
          if (_partHit(part, tokens, subTokens, text)) {
            partOk = true;
            break;
          }
        }
        if (!partOk) {
          all = false;
          break;
        }
      }
      if (all) return true;
    }
    return false;
  }
}

/// `xb_kwHit`：任一组的所有词都被 [text] 包含即命中（大小写不敏感）。
bool kwHit(String pattern, String text) {
  if (pattern.isEmpty || text.isEmpty) return false;
  final haystack = text.toLowerCase();
  for (final group in keywordGroups(pattern)) {
    var all = true;
    for (final word in group) {
      if (!haystack.contains(word)) {
        all = false;
        break;
      }
    }
    if (all) return true;
  }
  return false;
}

/// 按 `#` / `|` / `<br>` / 换行拆词（不拆空白），去空白、丢空词。
/// 站点在 `fanwei`、楼主、`xb_global_words_flat` 这些地方用的就是这套。
List<String> splitWords(String pattern) {
  if (pattern.isEmpty) return const <String>[];
  final cached = _wordCache[pattern];
  if (cached != null) return cached;
  final words = <String>[];
  for (final part in pattern.split(_wordSplitter)) {
    final word = part.trim();
    if (word.isNotEmpty) words.add(word);
  }
  if (_wordCache.length >= _wordCacheLimit) _wordCache.clear();
  _wordCache[pattern] = words;
  return words;
}

/// 精确匹配（网站 `xb_kwHitExact`，楼主维度用）。
bool exactHit(String pattern, String value) {
  if (pattern.isEmpty || value.isEmpty) return false;
  for (final word in splitWords(pattern)) {
    if (word == value) return true;
  }
  return false;
}

/// 关键词/屏蔽词组判定：true = 该组不通过（网站 `xb_checkMatchesLit`）。
bool _fieldFails(String gjc, String pbc, String value) {
  final keywords = gjc.trim();
  final blocked = pbc.trim();
  final keywordHit = keywords.isNotEmpty && kwHit(keywords, value);
  final blockedHit = blocked.isNotEmpty && kwHit(blocked, value);
  if (keywordHit && blockedHit) return true;
  if (keywords.isNotEmpty && !keywordHit) return true;
  if (blocked.isNotEmpty && blockedHit) return true;
  return false;
}

/// 精确版 `xb_checkMatchesExact`（楼主）。
bool _exactFieldFails(String gjc, String pbc, String value) {
  final keywords = gjc.trim();
  final blocked = pbc.trim();
  final keywordHit = keywords.isNotEmpty && exactHit(keywords, value);
  final blockedHit = blocked.isNotEmpty && exactHit(blocked, value);
  if (keywordHit && blockedHit) return true;
  if (keywords.isNotEmpty && !keywordHit) return true;
  if (blocked.isNotEmpty && blockedHit) return true;
  return false;
}

/// 标题作用域：`标题:xxx#内容:yyy`（20261104 起）。
bool hasScopePrefix(String pattern) {
  if (pattern.isEmpty) return false;
  if (!pattern.contains('标题') && !pattern.contains('内容')) return false;
  final prefix = RegExp(r'^(标题|内容)[:：]');
  for (final part in pattern.split(_wordSplitter)) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    if (prefix.hasMatch(trimmed)) return true;
    for (final word in trimmed.split(_spaceSplitter)) {
      if (prefix.hasMatch(word.trim())) return true;
    }
  }
  return false;
}

class _ScopeWord {
  final String scope; // title / content / both
  final String word;
  const _ScopeWord(this.scope, this.word);
}

List<List<_ScopeWord>> _scopeGroups(String pattern) {
  final groups = <List<_ScopeWord>>[];
  final groupPrefix = RegExp(r'^(标题|内容)[:：]\s*(.+)$');
  final wordPrefix = RegExp(r'^(标题|内容)[:：]\s*(.+)$');
  for (final part in pattern.split(_wordSplitter)) {
    var text = part.trim();
    if (text.isEmpty) continue;
    var defaultScope = 'both';
    final gm = groupPrefix.firstMatch(text);
    if (gm != null) {
      defaultScope = gm.group(1) == '标题' ? 'title' : 'content';
      text = gm.group(2)!.trim();
    }
    if (text.isEmpty) continue;
    final words = <_ScopeWord>[];
    for (final raw in text.split(_spaceSplitter)) {
      var word = raw.trim();
      if (word.isEmpty) continue;
      var scope = defaultScope;
      final wm = wordPrefix.firstMatch(word);
      if (wm != null) {
        scope = wm.group(1) == '标题' ? 'title' : 'content';
        word = wm.group(2)!.trim();
      }
      if (word.isNotEmpty) words.add(_ScopeWord(scope, word.toLowerCase()));
    }
    if (words.isNotEmpty) groups.add(words);
  }
  return groups;
}

bool _scopeGroupsHit(
  List<List<_ScopeWord>> groups,
  String title,
  String content,
) {
  if (groups.isEmpty) return false;
  final t = title.toLowerCase();
  final c = content.toLowerCase();
  final both = '$t\n$c';
  for (final group in groups) {
    if (group.isEmpty) continue;
    var all = true;
    for (final item in group) {
      final haystack = switch (item.scope) {
        'title' => t,
        'content' => c,
        _ => both,
      };
      if (!haystack.contains(item.word)) {
        all = false;
        break;
      }
    }
    if (all) return true;
  }
  return false;
}

/// `xb_kw_scoped_fail`：split 模式下标题/内容分开比。
bool _scopedTitleFails(String gjc, String pbc, String title, String content) {
  final gjcGroups = _scopeGroups(gjc.trim());
  final pbcGroups = _scopeGroups(pbc.trim());
  final gh = _scopeGroupsHit(gjcGroups, title, content);
  final ph = _scopeGroupsHit(pbcGroups, title, content);
  if (gh && ph) return true;
  if (gjcGroups.isNotEmpty && !gh) return true;
  if (pbcGroups.isNotEmpty && ph) return true;
  return false;
}

/// 标题字段判定（网站 `xb_row_title_fail`）。
bool _titleFails(FilterRule row, String title, String content) {
  if (row.isSplitTitle) {
    return _scopedTitleFails(row.titleGjc, row.titlePbc, title, content);
  }
  return _fieldFails(row.titleGjc, row.titlePbc, '$title\n$content');
}

/// 平台分支的楼主维度：认证商家 / 媒体号（2026-12 网站新增）。
const Set<String> _mediaAuthors = <String>{
  '办公研习社',
  '数码商品推荐',
  '家居Live',
  '免税情报局',
};

bool _platformAuthorFails(FilterRule row, FilterItem item) {
  final author = item.author;
  final renzheng = item.renzheng;
  bool special(String word) {
    if (word == '认证商家') return renzheng == '1';
    if (word == '媒体号') return _mediaAuthors.contains(author);
    return author.isNotEmpty && author == word;
  }

  for (final word in splitWords(row.authorPbc)) {
    if (special(word)) return true;
  }
  final gjcWords = splitWords(row.authorGjc);
  if (gjcWords.isNotEmpty) {
    var hasWord = false;
    for (final word in gjcWords) {
      hasWord = true;
      if (special(word)) return false;
    }
    if (hasWord) return true;
  }
  return false;
}

/// 楼主屏蔽词里的特殊词：认证商家（`data-renzheng=1`）。
bool _authorPbcCertified(String pbc, String renzheng) {
  if (renzheng != '1') return false;
  for (final word in splitWords(pbc)) {
    if (word == '认证商家') return true;
  }
  return false;
}

/// meta.php 价格提取 IIFE 的 Dart 版：标题里 `¥12.5` / `12.5元` 取数。
///
/// 主列表条目的 `data-price` 由服务端补，补不上的（老数据、非商品类条目）由
/// 前台从这个正则兜底；没有价格 → 空串（与 `data-price=""` 同义，价格规则放行）。
String priceFromTitle(String title) {
  final match = _titlePrice.firstMatch(title);
  if (match == null) return '';
  return match.group(1) ?? match.group(2) ?? '';
}

/// 按 `-` 取尾段（关注页/频道页的商城名回退口径）。无分隔符 → 空串。
String _trailingSegment(String text) {
  final index = text.lastIndexOf('-');
  return index < 0 ? '' : text.substring(index + 1);
}

/// 严格数值：空串或非有限数 → null（对应 `raw !== "" && isFinite(Number(raw))`）。
double? _asNumber(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final value = double.tryParse(text);
  if (value == null || !value.isFinite) return null;
  return value;
}

/// 宽松数值：只有空串才回 null，非数值 → NaN（网站频道分支就是直接 `Number()`，
/// NaN 参与比较恒为 false，等价于「该行价格约束不生效」）。
double? _looseNumber(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  return double.tryParse(text) ?? double.nan;
}

/// 注册天数。网站的 `daysComputed` 用 `new Date(s.replace(/-/g,'/'))`；这里额外
/// 兼容 10 位秒级时间戳（网站只有推送分支认它，DOM 分支会让它退化成 0 天而误杀
/// 条目——那种情况线上不会出现，没必要把这个坑一起搬过来）。
int? registrationAgeDays(Object? value) {
  if (value == null) return null;
  final text = value.toString().trim();
  if (text.isEmpty) return null;

  DateTime? registeredAt;
  final seconds = RegExp(r'^\d{10}$');
  if (seconds.hasMatch(text)) {
    registeredAt = DateTime.fromMillisecondsSinceEpoch(int.parse(text) * 1000);
  } else {
    final epoch = int.tryParse(text);
    if (epoch != null) {
      registeredAt = DateTime.fromMillisecondsSinceEpoch(
        epoch < 1000000000000 ? epoch * 1000 : epoch,
      );
    } else {
      // 站上形如 "2014-2-11"（月/日不补零），Dart 的 DateTime.parse 不一定吃。
      final match = RegExp(
        r'(\d{4})[-/](\d{1,2})[-/](\d{1,2})',
      ).firstMatch(text);
      if (match != null) {
        registeredAt = DateTime(
          int.parse(match.group(1)!),
          int.parse(match.group(2)!),
          int.parse(match.group(3)!),
        );
      }
    }
  }
  if (registeredAt == null) return null;

  final age = DateTime.now().difference(registeredAt);
  return age.isNegative ? 0 : age.inDays;
}

/// 归一化后的待筛选条目：DOM 列表项与推送项都映射成这一种输入。
class FilterItem {
  /// 标题。
  final String title;

  /// 正文/摘要（DOM `data-content`、推送 `content`）。
  final String content;

  /// 分类名（DOM `data-catename`、推送 `catename`）。
  final String category;

  /// 楼主（DOM `data-louzhu`、推送 `louzhu`）。
  final String author;

  /// 原始价格串，空串表示无价（网站区分「无价」与「0」）。
  final String price;

  /// 推送字段 `platforms`，关注页商城名优先取它。
  final String platforms;

  /// DOM `data-type`，值得买条目为 `smzdm`。
  final String type;

  /// DOM `data-brand`。
  final String brand;

  /// DOM `data-mall_name`。
  final String mallName;

  /// DOM `data-category_name`。
  final String categoryName;

  /// `data-tags` / push `tags`：站点的内容分类令牌（平台行分类判定用）。
  final String tags;

  /// `data-cate-label` / push `cate_label`（回退 `catename_v2`）。
  final String cateLabel;

  /// `data-catename-v2` / push `catename_v2`。
  final String catenameV2;

  /// `data-cate` / push `cate`。
  final String cate;

  /// `data-subcate` / push `subcate`。
  final String subcate;

  /// `data-renzheng` / push `renzheng`：`1` = 认证商家。
  final String renzheng;

  /// 分类 id：推送取 `cateid`，DOM 由 `figure.cgN` 推断。
  final int? cateId;

  /// 楼主注册时间（`data-louzhuregtime` / `louzhuregtime`）。
  final Object? authorRegistrationTime;

  /// `li.article-list.top`，置顶豁免；
  final bool isTop;

  const FilterItem({
    this.title = '',
    this.content = '',
    this.category = '',
    this.author = '',
    this.price = '',
    this.platforms = '',
    this.type = '',
    this.brand = '',
    this.mallName = '',
    this.categoryName = '',
    this.tags = '',
    this.cateLabel = '',
    this.catenameV2 = '',
    this.cate = '',
    this.subcate = '',
    this.renzheng = '',
    this.cateId,
    this.authorRegistrationTime,
    this.isTop = false,
  });

  factory FilterItem.fromArticle(ArticleListItem article) => FilterItem(
    title: article.title,
    content: article.summary,
    category: article.category,
    author: article.author,
    price: article.price,
    platforms: article.platforms,
    type: article.type,
    brand: article.brand,
    mallName: article.mallName,
    categoryName: article.categoryName,
    tags: article.tags,
    cateLabel: article.cateLabel,
    catenameV2: article.catenameV2,
    cate: article.cate,
    subcate: article.subcate,
    renzheng: article.renzheng,
    cateId: article.cateId,
    authorRegistrationTime: article.authorRegistrationTime,
    isTop: article.isTop,
  );

  /// 关注页/频道页里的「分类名」：`catename || category_name`。
  String get effectiveCategory => category.isNotEmpty ? category : categoryName;

  /// 分类规则比对用的文本：平台条目（值得买/慢慢买）没有 `catename`，站点取
  /// `tags` + 内容类目标签；普通条目取 `catename`（旧三段串）。
  String get categoryText {
    if (type == 'smzdm' || type == 'manmanmai') {
      final parts = [
        categoryName,
        tags,
        if (cateLabel.isNotEmpty) cateLabel else catenameV2,
      ].where((part) => part.isNotEmpty);
      final joined = parts.join('|');
      if (joined.isNotEmpty) return joined;
    }
    if (categoryName.isNotEmpty) return categoryName;
    return category;
  }

  /// 补价格：`data-price` 为空时按 meta.php 的价格提取 IIFE 从标题取。
  ///
  /// 网站两条路径的口径不同——服务端（`zdmserver=1`）在模板里补 `data-price`，
  /// 前台筛选则在 meta 里内联那段 IIFE；两条都只在**缺失**时补，所以这里补出来
  /// 的结果与网站一致，重复执行也幂等。
  FilterItem withPriceFromTitle() {
    if (price.isNotEmpty) return this;
    final extracted = priceFromTitle(title);
    if (extracted.isEmpty) return this;
    return FilterItem(
      title: title,
      content: content,
      category: category,
      author: author,
      price: extracted,
      platforms: platforms,
      type: type,
      brand: brand,
      mallName: mallName,
      categoryName: categoryName,
      tags: tags,
      cateLabel: cateLabel,
      catenameV2: catenameV2,
      cate: cate,
      subcate: subcate,
      renzheng: renzheng,
      cateId: cateId,
      authorRegistrationTime: authorRegistrationTime,
      isTop: isTop,
    );
  }
}

/// 一行筛选规则（`xb_global_filter.rows[i]` / `xb_config` 的值）。
class FilterRule {
  /// `Status === 1` 才生效（网站用的是严格不等，字符串 `"1"` 不算启用）。
  final bool enabled;

  /// `fanwei` 生效范围，空 = 全板块。
  final String scope;

  final String titleGjc;
  final String titlePbc;
  final String categoryGjc;
  final String categoryPbc;

  /// 网站目前没有任何分支读 `brand_*`，解析保留以便对齐结构。
  final String brandGjc;
  final String brandPbc;

  final String mallGjc;
  final String mallPbc;
  final String authorGjc;
  final String authorPbc;

  /// 值得买行的 type（只有 `smzdm` 分支会用到）。
  final String type;

  /// 值得买行的商城名。
  final String mallName;

  /// `title_scope`：`all`（默认，标题+内容一起）或 `split`（标题/内容分开）。
  final String titleScope;

  final String minPrice;
  final String maxPrice;

  const FilterRule({
    this.enabled = false,
    this.scope = '',
    this.titleGjc = '',
    this.titlePbc = '',
    this.categoryGjc = '',
    this.categoryPbc = '',
    this.brandGjc = '',
    this.brandPbc = '',
    this.mallGjc = '',
    this.mallPbc = '',
    this.authorGjc = '',
    this.authorPbc = '',
    this.type = '',
    this.mallName = '',
    this.titleScope = '',
    this.minPrice = '',
    this.maxPrice = '',
  });

  factory FilterRule.fromJson(Map<String, dynamic> json) {
    String text(String key) {
      final value = json[key];
      return value == null ? '' : value.toString();
    }

    return FilterRule(
      enabled: json['Status'] is num && json['Status'] == 1,
      scope: text('fanwei'),
      titleGjc: text('title_gjc'),
      titlePbc: text('title_pbc'),
      categoryGjc: text('category_gjc'),
      categoryPbc: text('category_pbc'),
      brandGjc: text('brand_gjc'),
      brandPbc: text('brand_pbc'),
      mallGjc: text('mall_gjc'),
      mallPbc: text('mall_pbc'),
      authorGjc: text('louzhu_gjc'),
      authorPbc: text('louzhu_pbc'),
      type: text('type'),
      mallName: text('mall_name'),
      titleScope: text('title_scope'),
      minPrice: text('Miprice'),
      maxPrice: text('Mxprice'),
    );
  }

  /// 从 JS 对象字面量解析一行；行内出现裸变量（`title_gjc:k` 这种 `xbquick`
  /// 快捷筛选行，只有 URL 带 `?k=` 时才会顶替服务端配置）→ 返回 null 跳过。
  static FilterRule? fromJsObjectLiteral(String body) {
    final fields = <String, dynamic>{};
    for (final match in _configField.allMatches(body)) {
      final key = match.group(1)!;
      final quoted = match.group(2) ?? match.group(3);
      if (quoted != null) {
        fields[key] = quoted
            .replaceAll(r'\"', '"')
            .replaceAll(r"\'", "'")
            .replaceAll(r'\\', r'\');
        continue;
      }
      final bare = (match.group(4) ?? '').trim();
      final number = num.tryParse(bare);
      if (number != null) {
        fields[key] = number;
        continue;
      }
      return null; // 裸 JS 变量，整行不可用
    }
    if (fields.isEmpty) return null;
    return FilterRule.fromJson(fields);
  }

  bool get hasPriceBound =>
      _asNumber(minPrice) != null || _asNumber(maxPrice) != null;

  /// `xb_scope_mode(row)`：显式 split，或关键词里出现「标题:」「内容:」前缀。
  bool get isSplitTitle =>
      titleScope.trim() == 'split' ||
      hasScopePrefix(titleGjc) ||
      hasScopePrefix(titlePbc);

  /// 复制一份、只改启用状态（用户中心规则行列表就地翻转开关用）。
  FilterRule copyWithEnabled(bool value) => FilterRule(
    enabled: value,
    scope: scope,
    titleGjc: titleGjc,
    titlePbc: titlePbc,
    categoryGjc: categoryGjc,
    categoryPbc: categoryPbc,
    brandGjc: brandGjc,
    brandPbc: brandPbc,
    mallGjc: mallGjc,
    mallPbc: mallPbc,
    authorGjc: authorGjc,
    authorPbc: authorPbc,
    type: type,
    mallName: mallName,
    titleScope: titleScope,
    minPrice: minPrice,
    maxPrice: maxPrice,
  );

  /// `xb_row_scope_ok`：本行的 `fanwei` 是否覆盖这条分类名。
  ///
  /// 与全局筛选的板块 token 判定不是一回事——这里只做「任一 fanwei 词是
  /// catename 的子串」，`fanwei` 留空 = 全部生效。
  bool scopeHitsCatename(String catename) {
    final trimmed = scope.trim();
    if (trimmed.isEmpty) return true;
    for (final word in splitWords(trimmed)) {
      if (catename.contains(word)) return true;
    }
    return false;
  }

  /// 行是否带正向条件（`xb_rows_pass` 用它决定该行算不算「包含判定」行）。
  bool get hasIncludeCondition =>
      titleGjc.trim().isNotEmpty ||
      categoryGjc.trim().isNotEmpty ||
      authorGjc.trim().isNotEmpty ||
      hasPriceBound;
}

/// 「我的关注」召回条件 `window.xb_guanzhu_recall`。
///
/// 只作用于推送条目（SSR 列表已由服务端按同一条件召回，网站不会二次过滤）。
class GuanzhuRecall {
  final List<String> keywords;
  final List<String> authors;
  final List<String> excludes;
  final String operator;

  const GuanzhuRecall({
    this.keywords = const [],
    this.authors = const [],
    this.excludes = const [],
    this.operator = '',
  });

  static const GuanzhuRecall empty = GuanzhuRecall();

  factory GuanzhuRecall.fromJson(Object? json) {
    if (json is! Map) return GuanzhuRecall.empty;
    List<String> list(Object? value) => value is List
        ? value.map((e) => e?.toString() ?? '').toList()
        : const <String>[];
    return GuanzhuRecall(
      keywords: list(json['keywords']),
      authors: list(json['authors']),
      excludes: list(json['excludes']),
      operator: json['operator']?.toString() ?? '',
    );
  }

  /// `guanzhu_push_guard`：true = 放行。
  bool passes(FilterItem item) {
    // 匹配文本是「标题 + 分类名」直接拼接，再接换行 + 正文（网站原样如此）。
    // 这里用的是推送字段 `catename`，不带 `category_name` 回退（那是
    // `xb_listfilter` 的口径）。
    final text = '${item.title}${item.category}\n${item.content}';

    for (final word in excludes) {
      if (word.isNotEmpty && kwHit(word, text)) return false;
    }

    var keywordHit = false;
    var keywordValid = 0;
    var keywordAll = true;
    for (final word in keywords) {
      if (word.isEmpty) continue;
      keywordValid++;
      if (kwHit(word, text)) {
        keywordHit = true;
      } else {
        keywordAll = false;
      }
    }

    var authorHit = false;
    var authorValid = 0;
    for (final word in authors) {
      if (word.isEmpty) continue;
      authorValid++;
      if (kwHit(word, item.author)) authorHit = true;
    }

    if (keywordValid == 0 && authorValid == 0) return true;
    if (keywordValid > 0 && authorValid > 0) {
      if (operator == 'AND') return keywordAll && authorHit;
      return keywordHit || authorHit;
    }
    if (keywordValid > 0) return operator == 'AND' ? keywordAll : keywordHit;
    return authorHit;
  }
}

/// 全局筛选 `window.xb_global_filter`。
class GlobalFilter {
  /// 网站的 `Number(cfg.status) !== 1` 会做数值转换，所以字符串 `"1"` 也算启用。
  final int status;
  final List<String> bankuai;
  final String authorRegDays;
  final List<FilterRule> rows;

  /// `legacy` 旧键兜底：只有在没有 `rows` 且 `kw == 1` 时才走屏蔽语义。
  final bool legacyKeywordEnabled;
  final List<String> legacyKeywords;
  final List<String> legacyScopes;

  const GlobalFilter({
    this.status = 0,
    this.bankuai = const [],
    this.authorRegDays = '',
    this.rows = const [],
    this.legacyKeywordEnabled = false,
    this.legacyKeywords = const [],
    this.legacyScopes = const [],
  });

  static const GlobalFilter empty = GlobalFilter();

  /// 解析 meta.php 里的 `window.xb_global_filter={...}`；缺失/坏 JSON → 空规则。
  factory GlobalFilter.fromMetaScript(String script) {
    final raw = _rawAssignment(script, 'window.xb_global_filter');
    if (raw == null) return GlobalFilter.empty;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return GlobalFilter.empty;
    }
    return GlobalFilter.fromJsonValue(decoded);
  }

  /// 直接吃已解码的 JSON（`window.xb_global_filter` / `window.xb_global_fe_filter`
  /// 的载荷同构；后者只有 status/rows，其余键缺省即「无约束」）。
  factory GlobalFilter.fromJsonValue(Object? decoded) {
    if (decoded is! Map) return GlobalFilter.empty;

    final statusRaw = decoded['status'];
    final legacy = decoded['legacy'] is Map
        ? Map<String, dynamic>.from(decoded['legacy'] as Map)
        : const <String, dynamic>{};

    return GlobalFilter(
      status: _numericFlag(statusRaw),
      bankuai: _stringList(decoded['bankuai']),
      authorRegDays: decoded['louzhuregtime']?.toString() ?? '',
      rows: _ruleList(decoded['rows']),
      legacyKeywordEnabled: _numericFlag(legacy['kw']) == 1,
      legacyKeywords: _stringList(legacy['keywords']),
      legacyScopes: _stringList(legacy['fanwei']),
    );
  }

  /// 主列表条目（DOM）。价格区间同样生效——20261001 起网站两个入口都走
  /// `xb_row_pass`，不再有「SSR 路径不校验价格」的不对称。
  bool keepsListItem(FilterItem item, List<String> scopes) =>
      _keeps(item, scopes);

  /// 推送条目（JSON）。与主列表判定完全相同（见上）。
  bool keepsPushItem(FilterItem item, List<String> scopes) =>
      _keeps(item, scopes);

  bool _keeps(FilterItem item, List<String> scopes) {
    final gate = _gate(scopes);
    if (gate == null) return true;
    return _applyGate(item, gate);
  }

  /// `xb_global_gate`：当前板块适用的规则；null = 本板块不做全局筛选。
  _GlobalGate? _gate(List<String> scopes) {
    if (status != 1) return null;

    final mappedScopes = scopes.map(XbTaxonomy.scopeToken).toList();
    if (bankuai.isNotEmpty && !bankuai.any(mappedScopes.contains)) {
      return null;
    }

    final hasRows = rows.isNotEmpty;
    final applicable = <FilterRule>[];
    if (hasRows) {
      for (final row in rows) {
        if (_scopeMatches(row.scope, scopes)) applicable.add(row);
      }
      // 没有任何行声明本板块 → 本板块直通，避免板块间规则互相清空。
      if (applicable.isEmpty) return null;
    }

    final legacyOn = !hasRows && legacyKeywordEnabled;
    final keywords = legacyOn && legacyKeywords.isNotEmpty
        ? legacyKeywords
        : null;
    final inScopeWords = legacyOn && legacyScopes.isNotEmpty
        ? legacyScopes
        : null;
    // 网站用的是 `Number(louzhuregtime)`，可以是小数（如 "30.5"）。
    final regDays = _asNumber(authorRegDays);

    if (!hasRows &&
        keywords == null &&
        inScopeWords == null &&
        regDays == null) {
      return null;
    }
    return _GlobalGate(
      rows: hasRows ? applicable : null,
      keywords: keywords,
      legacyScopes: inScopeWords,
      authorRegDays: regDays,
    );
  }

  bool _applyGate(FilterItem item, _GlobalGate gate) {
    final rows = gate.rows;
    if (rows != null) {
      var kept = false;
      for (final row in rows) {
        if (filterRowPass(row, item)) {
          kept = true;
          break;
        }
      }
      if (!kept) return false;
    } else {
      final legacyScopes = gate.legacyScopes;
      if (legacyScopes != null) {
        var inScope = false;
        for (final word in legacyScopes) {
          // 全局筛选（含 legacy 兜底）一律只看 data-catename，不回退
          // data-category_name——网站这两条路径就是取 catename。
          if (item.category.startsWith(word)) {
            inScope = true;
            break;
          }
        }
        if (!inScope) return true; // 不在范围内 → 直通
      }
      final keywords = gate.keywords;
      if (keywords != null) {
        final haystack = '${item.title}\n${item.content}\n${item.author}';
        for (final word in keywords) {
          if (word.isNotEmpty && haystack.contains(word)) return false;
        }
      }
    }

    final regDays = gate.authorRegDays;
    if (regDays != null && item.authorRegistrationTime != null) {
      final age = registrationAgeDays(item.authorRegistrationTime);
      if (age != null && age < regDays) return false;
    }
    return true;
  }
}

/// 分类字段判定：规则里出现词表标签时按分类令牌/标签匹配，否则按文本包含。
bool _categoryRuleFails(String gjc, String pbc, FilterItem item, String text) {
  final keywords = gjc.trim();
  final blocked = pbc.trim();
  if (keywords.isEmpty && blocked.isEmpty) return false;
  final tokens = XbTaxonomy.tokens(item.cate);
  final subTokens = XbTaxonomy.tokens(item.subcate);
  if (XbTaxonomy.containsToken(keywords) || XbTaxonomy.containsToken(blocked)) {
    final gjcHit =
        keywords.isEmpty ||
        XbTaxonomy.fieldHit(keywords, tokens, subTokens, text);
    final pbcHit =
        blocked.isNotEmpty &&
        XbTaxonomy.fieldHit(blocked, tokens, subTokens, text);
    return !gjcHit || pbcHit;
  }
  return _fieldFails(keywords, blocked, text);
}

/// 分类屏蔽词是否命中（`xb_rows_pass` 的全局否决）。
bool _categoryPbcHits(String pbc, FilterItem item, String text) {
  final blocked = pbc.trim();
  if (blocked.isEmpty) return false;
  if (XbTaxonomy.containsToken(blocked)) {
    return XbTaxonomy.fieldHit(
      blocked,
      XbTaxonomy.tokens(item.cate),
      XbTaxonomy.tokens(item.subcate),
      text,
    );
  }
  return kwHit(blocked, text);
}

/// `xb_row_pass`：一行规则对一条条目的判定。
///
/// 六组字段全空且无价格约束 → 直通；否则价格区间（只约束有价条目）、标题
/// （`title + "\n" + content`）、分类、楼主三组各自判定。两个引擎
/// （全局筛选行、`xb_rows_pass` 的正向行）共用这一份判定。
bool filterRowPass(
  FilterRule row,
  FilterItem item, {
  String? mall,
  String? categoryText,
}) {
  final titleGjc = row.titleGjc.trim();
  final titlePbc = row.titlePbc.trim();
  final categoryGjc = row.categoryGjc.trim();
  final categoryPbc = row.categoryPbc.trim();
  final mallGjc = row.mallGjc.trim();
  final mallPbc = row.mallPbc.trim();
  final authorGjc = row.authorGjc.trim();
  final authorPbc = row.authorPbc.trim();

  final minPrice = _asNumber(row.minPrice);
  final maxPrice = _asNumber(row.maxPrice);

  final fieldsEmpty =
      titleGjc.isEmpty &&
      titlePbc.isEmpty &&
      categoryGjc.isEmpty &&
      categoryPbc.isEmpty &&
      mallGjc.isEmpty &&
      mallPbc.isEmpty &&
      authorGjc.isEmpty &&
      authorPbc.isEmpty;
  if (fieldsEmpty && minPrice == null && maxPrice == null) return true;

  if (minPrice != null || maxPrice != null) {
    final price = _asNumber(item.price);
    // 无价条目放行（频道线报/首页非商品条目大量无价）。
    if (price != null &&
        ((minPrice != null && price < minPrice) ||
            (maxPrice != null && price > maxPrice))) {
      return false;
    }
  }

  if (_titleFails(row, item.title, item.content)) return false;

  if (categoryGjc.isNotEmpty || categoryPbc.isNotEmpty) {
    final text = categoryText ?? item.categoryText;
    if (text.isEmpty) return false;
    if (_categoryRuleFails(categoryGjc, categoryPbc, item, text)) return false;
  }

  if (mallGjc.isNotEmpty || mallPbc.isNotEmpty) {
    final m =
        (mall ??
                (item.mallName.isNotEmpty
                    ? item.mallName
                    : (item.platforms.isNotEmpty
                          ? item.platforms
                          : _trailingSegment(item.effectiveCategory))))
            .trim();
    if (m.isEmpty) return false;
    if (_fieldFails(mallGjc, mallPbc, m)) return false;
  }

  if (_authorPbcCertified(authorPbc, item.renzheng)) return false;
  if (authorGjc.isNotEmpty || authorPbc.isNotEmpty) {
    if (item.author.isEmpty) return false;
    final pbcForExact = splitWords(
      authorPbc,
    ).where((word) => word != '认证商家').join('|');
    if (_exactFieldFails(authorGjc, pbcForExact, item.author)) return false;
  }
  return true;
}

/// 一条规则是否「空行」（网站 `xb_global_row_is_empty` / `xb_rows_pass` 的
/// `isEmptyRow`，`fanwei` 也算条件）。
bool _ruleIsEmpty(FilterRule row) {
  if (row.titleGjc.trim().isNotEmpty ||
      row.titlePbc.trim().isNotEmpty ||
      row.categoryGjc.trim().isNotEmpty ||
      row.categoryPbc.trim().isNotEmpty ||
      row.mallGjc.trim().isNotEmpty ||
      row.mallPbc.trim().isNotEmpty ||
      row.authorGjc.trim().isNotEmpty ||
      row.authorPbc.trim().isNotEmpty ||
      row.scope.trim().isNotEmpty) {
    return false;
  }
  return !row.hasPriceBound;
}

/// `xb_rows_pass`：一组规则行对一条条目的判定（首页推送守卫 `xb_json_guard`
/// 与首页内联的 DOM 块用它，语义与 `xb_listfilter` 的「行间 OR」不同）。
///
/// - 只挑 `fanwei` 覆盖本条 catename 的行；一条都不覆盖 → 整条丢弃；
/// - **屏蔽词（pbc）是全局否决**：任一行命中标题/分类/楼主的屏蔽词 → 丢弃；
/// - 正向条件行（标题/分类/楼主关键词或价格区间）之间是 OR：至少一行完整通过；
///   没有正向行时只看屏蔽词。
bool pageRowsPass(List<FilterRule> rows, FilterItem item) {
  if (rows.isEmpty) return false;

  final realRows = rows.where((row) => !_ruleIsEmpty(row)).toList();
  if (realRows.isEmpty) return true;

  final text = '${item.title}\n${item.content}';
  final mall = item.mallName.isNotEmpty
      ? item.mallName
      : _trailingSegment(item.effectiveCategory);

  final applicable = realRows
      .where((row) => row.scopeHitsCatename(item.category))
      .toList();
  if (applicable.isEmpty) return false;

  var hasInclude = false;
  var includePassed = false;
  for (final row in applicable) {
    final minPrice = _asNumber(row.minPrice);
    final maxPrice = _asNumber(row.maxPrice);

    if (row.isSplitTitle) {
      if (_scopedTitleFails('', row.titlePbc, item.title, item.content)) {
        return false;
      }
    } else if (splitWords(row.titlePbc.trim()).isNotEmpty &&
        text != '\n' &&
        kwHit(row.titlePbc.trim(), text)) {
      return false;
    }
    if (_categoryPbcHits(row.categoryPbc, item, item.category)) {
      return false;
    }
    if (mall.isNotEmpty && kwHit(row.mallPbc.trim(), mall)) {
      return false;
    }
    if (_authorPbcCertified(row.authorPbc, item.renzheng)) return false;
    if (item.author.isNotEmpty &&
        exactHit(
          splitWords(row.authorPbc).where((word) => word != '认证商家').join('|'),
          item.author,
        )) {
      return false;
    }

    final price = _asNumber(item.price);
    if (price != null &&
        ((minPrice != null && price < minPrice) ||
            (maxPrice != null && price > maxPrice))) {
      return false;
    }

    final hasPositive =
        row.titleGjc.trim().isNotEmpty ||
        row.categoryGjc.trim().isNotEmpty ||
        row.mallGjc.trim().isNotEmpty ||
        row.authorGjc.trim().isNotEmpty ||
        minPrice != null ||
        maxPrice != null ||
        row.scope.trim().isNotEmpty;
    if (!hasPositive) continue;
    hasInclude = true;
    final pureScope =
        row.scope.trim().isNotEmpty &&
        row.titleGjc.trim().isEmpty &&
        row.categoryGjc.trim().isEmpty &&
        row.mallGjc.trim().isEmpty &&
        row.authorGjc.trim().isEmpty &&
        minPrice == null &&
        maxPrice == null;
    if (pureScope) includePassed = true;
    if (!includePassed &&
        filterRowPass(row, item, mall: mall, categoryText: item.category)) {
      includePassed = true;
    }
  }
  if (hasInclude && !includePassed) return false;
  return true;
}

class _GlobalGate {
  final List<FilterRule>? rows;
  final List<String>? keywords;
  final List<String>? legacyScopes;
  final double? authorRegDays;

  const _GlobalGate({
    this.rows,
    this.keywords,
    this.legacyScopes,
    this.authorRegDays,
  });
}

/// 页面级筛选 `window.xb_config` + 召回守卫 `window.xb_guanzhu_recall`。
///
/// 站点结构（真实样本）：`xb_config` 既可能是数组 `[{...}]`，也可能是对象
/// `{"zdmdefault":{...}}` —— 网站用 `Object.values()` 遍历，两种都能吃。
class PageFilterRules {
  /// `window.xb_page_flag`：`guanzhu`（我的关注）/ `index`（微博、好单、值得买
  /// 等频道页）/ 空（普通分类页，此时才由全局筛选兜底）。
  final String pageFlag;

  /// 页面自己的规则行（已跳过裸变量行）。
  final List<FilterRule> rows;

  /// 我的关注召回条件。
  final GuanzhuRecall recall;

  /// `window.xb_guanzhu_poll_on`：关注页轮询开关。登录且该关注位有自定义召回
  /// 才是 1；不为 1 时网站的 `xb_listfilter` 对关注页**一行都不放行**（游客那
  /// 一份 xb_config 是空对象，所以游客不受影响）。
  final int? pollOn;

  /// `window.xb_channel_guard`：频道页（微博/好单）推送的板块守卫。
  final ChannelGuard? channelGuard;

  /// `window.xb_page_sub`：值得买页的平台细分（`tb`/`jd`/`tb_jd` 等）。
  final String pageSub;

  const PageFilterRules({
    this.pageFlag = '',
    this.rows = const [],
    this.recall = GuanzhuRecall.empty,
    this.pollOn,
    this.channelGuard,
    this.pageSub = '',
  });

  static const PageFilterRules empty = PageFilterRules();

  factory PageFilterRules.fromCategoryMetaScript(String script) {
    return PageFilterRules(
      pageFlag: _rawAssignment(script, 'window.xb_page_flag') ?? '',
      rows: _parseConfig(_rawAssignment(script, 'window.xb_config')),
      recall: GuanzhuRecall.fromJson(
        _decodeAssignment(script, 'window.xb_guanzhu_recall'),
      ),
      pollOn: _intFlag(_rawAssignment(script, 'window.xb_guanzhu_poll_on')),
      channelGuard: ChannelGuard.fromRaw(
        _rawAssignment(script, 'window.xb_channel_guard'),
      ),
      pageSub: _stringLiteral(_rawAssignment(script, 'window.xb_page_sub')),
    );
  }

  /// 页面是否声明了自己的规则（此时网站会跳过全局筛选）。
  bool get hasPageRules => pageFlag.isNotEmpty;

  /// `xb_listfilter`：true = 保留。行间 OR，全空行直通。
  bool keeps(FilterItem item) {
    final enabled = rows.where((row) => row.enabled).toList();
    // 无启用规则 → 不筛选展示全部（网站与"未设置规则走默认配置"语义一致）。
    if (enabled.isEmpty) return true;

    final channel = _channelOf(item);
    for (final row in enabled) {
      // 关注页分支必须排在频道分支之前：关注页混有微博/好单条目，
      // 落入频道分支会按"中段/尾段"语义错配。
      if (pageFlag == 'guanzhu') {
        // 轮询没开时网站直接跳到下一行 —— 每行都跳过就等于整页清空。
        if (pollOn != 1) continue;
        if (_guanzhuRowPass(row, item)) return true;
        continue;
      }
      if (channel.isNotEmpty) {
        if (_channelRowPass(row, item, channel)) return true;
        continue;
      }
      if (item.type != 'smzdm' && item.type != 'manmanmai') continue;
      if (_zdmRowPass(row, item)) return true;
    }
    return false;
  }

  /// 关注页分支：价格 → 标题 → 分类 → 商城 → 楼主。
  bool _guanzhuRowPass(FilterRule row, FilterItem item) {
    final category = item.effectiveCategory;
    final categoryText = item.cateLabel.isEmpty
        ? category
        : (category.isEmpty ? item.cateLabel : '$category|${item.cateLabel}');
    final mall = item.platforms.isNotEmpty
        ? item.platforms
        : _trailingSegment(category);
    final minPrice = _asNumber(row.minPrice);
    final maxPrice = _asNumber(row.maxPrice);

    final allEmpty =
        minPrice == null &&
        maxPrice == null &&
        row.titleGjc.trim().isEmpty &&
        row.titlePbc.trim().isEmpty &&
        row.categoryGjc.trim().isEmpty &&
        row.categoryPbc.trim().isEmpty &&
        row.mallGjc.trim().isEmpty &&
        row.mallPbc.trim().isEmpty &&
        row.authorGjc.trim().isEmpty &&
        row.authorPbc.trim().isEmpty;
    if (allEmpty) return true;

    if (minPrice != null || maxPrice != null) {
      // 网站关注页分支只约束「有价的条目」：无价/非数字价格不拦。
      final price = _asNumber(item.price);
      if (price != null) {
        if (minPrice != null && price < minPrice) return false;
        if (maxPrice != null && price > maxPrice) return false;
      }
    }

    if (item.title.isNotEmpty && _titleFails(row, item.title, item.content)) {
      return false;
    }
    if (categoryText.isNotEmpty &&
        _categoryRuleFails(
          row.categoryGjc,
          row.categoryPbc,
          item,
          categoryText,
        )) {
      return false;
    }
    if (mall.isEmpty) {
      if (row.mallGjc.trim().isNotEmpty) return false;
    } else if (_fieldFails(row.mallGjc, row.mallPbc, mall)) {
      return false;
    }
    if (_authorPbcCertified(row.authorPbc, item.renzheng)) return false;
    if (item.author.isEmpty) {
      if (row.authorGjc.trim().isNotEmpty) return false;
    } else {
      final pbc = splitWords(
        row.authorPbc,
      ).where((word) => word != '认证商家').join('|');
      if (_exactFieldFails(row.authorGjc, pbc, item.author)) return false;
    }
    return true;
  }

  /// 频道页分支（微博线报/好单线报）：分类取 catename 中段、商城取尾段。
  bool _channelRowPass(FilterRule row, FilterItem item, String channel) {
    final segments = _channelSplit(item.effectiveCategory, channel);
    final categoryText = item.cateLabel.isEmpty
        ? segments.category
        : (segments.category.isEmpty
              ? item.cateLabel
              : '${segments.category}|${item.cateLabel}');

    final minPrice = _looseNumber(row.minPrice);
    final maxPrice = _looseNumber(row.maxPrice);
    if (minPrice != null || maxPrice != null) {
      // 频道线报大量无价格，网站对无价条目放行（与值得买分支相反）。
      final price = _asNumber(item.price);
      if (price != null) {
        if (minPrice != null && price < minPrice) return false;
        if (maxPrice != null && price > maxPrice) return false;
      }
    }

    if (item.title.isNotEmpty || item.content.isNotEmpty) {
      if (_titleFails(row, item.title, item.content)) return false;
    }
    if (categoryText.isNotEmpty &&
        _categoryRuleFails(
          row.categoryGjc,
          row.categoryPbc,
          item,
          categoryText,
        )) {
      return false;
    }
    if (segments.mall.isNotEmpty &&
        _fieldFails(row.mallGjc, row.mallPbc, segments.mall)) {
      return false;
    }
    if (_authorPbcCertified(row.authorPbc, item.renzheng)) return false;
    if (row.authorGjc.trim().isNotEmpty || row.authorPbc.trim().isNotEmpty) {
      final pbc = splitWords(
        row.authorPbc,
      ).where((word) => word != '认证商家').join('|');
      if (item.author.isEmpty ||
          _exactFieldFails(row.authorGjc, pbc, item.author)) {
        return false;
      }
    }
    return true;
  }

  /// 平台分支（值得买 `smzdm` / 慢慢买 `manmanmai`）。
  bool _zdmRowPass(FilterRule row, FilterItem item) {
    // 2026-12 网站修正了商城名的实参方向：`xb_kwHit(规则.mall_name, 条目.mall_name)`。
    if (row.mallName.isNotEmpty &&
        item.mallName.isNotEmpty &&
        !kwHit(row.mallName, item.mallName)) {
      return false;
    }

    final minPrice = _asNumber(row.minPrice);
    final maxPrice = _asNumber(row.maxPrice);
    // 网站这条分支只对"有价的条目"校验区间：无价条目照常放行。
    if (minPrice != null || maxPrice != null) {
      final price = _asNumber(item.price);
      if (price != null) {
        if (minPrice != null && price < minPrice) return false;
        if (maxPrice != null && price > maxPrice) return false;
      }
    }

    // 平台行的分类文本 = 站点标签 + 内容类目标签。
    final categoryText = [
      item.tags,
      item.cateLabel.isNotEmpty ? item.cateLabel : item.catenameV2,
    ].where((part) => part.isNotEmpty).join('|');

    // 商品类目命中标题屏蔽词时直接否决；命中标题关键词时视为标题已通过。
    final catName = item.categoryName;
    var titlePassedByCategory = false;
    if (catName.isNotEmpty) {
      if (kwHit(row.titlePbc, catName)) return false;
      titlePassedByCategory =
          row.titleGjc.isNotEmpty && kwHit(row.titleGjc, catName);
    }

    if (!titlePassedByCategory &&
        (item.title.isNotEmpty || item.content.isNotEmpty) &&
        _titleFails(row, item.title, item.content)) {
      return false;
    }

    if (categoryText.isNotEmpty &&
        _categoryRuleFails(
          row.categoryGjc,
          row.categoryPbc,
          item,
          categoryText,
        )) {
      return false;
    }
    if (item.mallName.isNotEmpty &&
        _fieldFails(row.mallGjc, row.mallPbc, item.mallName)) {
      return false;
    }

    if (_platformAuthorFails(row, item)) return false;
    return true;
  }
}

/// `window.xb_channel_guard`：频道页（微博/好单）推送的板块守卫。
///
/// 子频道页（`/category-haodan-jd/` 这类）cateid 与父频道相同，靠
/// `platformNames`/`cateName` 把推送按中段（标签）/尾段（平台）再筛一层。
class ChannelGuard {
  /// `weibo` / `haodan`。
  final String channel;

  /// 推送条目必须属于这个分类 id。
  final int? cateId;

  /// 中段（标签）必须包含的词；空 = 不限。
  final String cateName;

  /// 尾段（平台）必须**等值**命中的名字；空 = 不限。
  final List<String> platformNames;

  /// 2026-12 新增：`catPrefix`（如「好单线报-」），优先于按 channel 推导的前缀。
  final String catPrefix;

  const ChannelGuard({
    this.channel = '',
    this.cateId,
    this.cateName = '',
    this.platformNames = const [],
    this.catPrefix = '',
  });

  /// 解析 `window.xb_channel_guard={...}`（合法 JSON，取值都是引号串/数组）。
  static ChannelGuard? fromRaw(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    return ChannelGuard(
      channel: decoded['channel']?.toString() ?? '',
      cateId: _asNumber(decoded['cateId']?.toString() ?? '')?.toInt(),
      cateName: decoded['cateName']?.toString() ?? '',
      platformNames: _stringList(decoded['platformNames']),
      catPrefix: decoded['catPrefix']?.toString() ?? '',
    );
  }
}

/// 频道守卫判定：true = 放行。对应网站 worker 里的 `if (window.xb_channel_guard)`。
bool channelGuardPass(ChannelGuard guard, FilterItem item) {
  if (guard.cateId != null && item.cateId != guard.cateId) return false;
  final segments = _channelSplit(
    item.category,
    guard.channel,
    catPrefix: guard.catPrefix,
  );
  if (guard.cateName.isNotEmpty &&
      !segments.category.contains(guard.cateName)) {
    return false;
  }
  if (guard.platformNames.isNotEmpty &&
      !guard.platformNames.contains(segments.mall)) {
    return false;
  }
  return true;
}

/// 推送条目：页面自己的守卫（召回/频道/页面规则）→ 全局筛选。
///
/// 顺序与作用范围逐页对齐网站 worker（各页的 handler 是服务端按页型拼的）：
///
/// | 页型 | 页面守卫 | 全局筛选 scope |
/// |---|---|---|
/// | 首页 | `xb_json_guard`（xb_config 行按 `xb_rows_pass`） | `["推送","主列表","首页"]` |
/// | 频道页（微博/好单） | `xb_channel_guard` → `xb_listfilter` | 服务端下发的 scope |
/// | 我的关注 | `guanzhu_push_guard` → `xb_listfilter` | 同上 |
/// | 值得买 | 平台细分 → `xb_listfilter` | 无（该页 handler 不调全局 JSON 筛选） |
/// | 普通分类页 | 无 | 同上 |
///
/// [pushScopes] 为 null 表示这一页的推送不走全局筛选（值得买）。
bool keepPushItem(
  FilterItem item, {
  GlobalFilter? global,
  PageFilterRules? page,
  List<FilterRule> guardRows = const [],
  List<String> jsonFanwei = const [],
  bool usesJsonGuard = false,
  List<String>? pushScopes,
}) {
  if (page != null) {
    if (page.pageFlag == 'guanzhu') {
      if (!page.recall.passes(item)) return false;
      if (!page.keeps(item)) return false;
    } else if (page.channelGuard != null) {
      if (!channelGuardPass(page.channelGuard!, item)) return false;
      if (!page.keeps(item)) return false;
    } else if (usesJsonGuard) {
      if (!jsonGuardPass(guardRows, item, jsonFanwei)) return false;
    } else if (page.pageFlag == 'index') {
      // 值得买：平台细分（`tb`/`jd`/`tb_jd` 走 platforms，其余等值比较）→ 页面规则。
      if (!_pageSubPass(page.pageSub, item)) return false;
      if (!page.keeps(item)) return false;
    }
  }
  if (global != null && pushScopes != null) {
    if (!global.keepsPushItem(item, pushScopes)) return false;
  }
  return true;
}

/// `xb_json_guard`：首页推送守卫 —— `xb_json_fanwei` 召回 + `xb_config` 行。
bool jsonGuardPass(
  List<FilterRule> configRows,
  FilterItem item,
  List<String> jsonFanwei,
) {
  if (jsonFanwei.isNotEmpty) {
    // 本站默认空数组；非空时是「分类名必须包含任一词」的召回范围。
    var hit = false;
    for (final word in jsonFanwei) {
      if (item.category.contains(word)) {
        hit = true;
        break;
      }
    }
    if (!hit) return false;
  }
  final rows = configRows.where((row) => row.enabled).toList();
  if (rows.isEmpty) return true;
  return pageRowsPass(rows, item);
}

/// 值得买页的 `xb_page_sub` 平台细分（`window.xb_page_sub` 为空 = 不限）。
///
/// 网站还有 `zhengdian`/`maochao` 两个档，判据是推送条目上的同名字段
/// （`xindata.zhengdian === 1`）；这两个字段 App 的条目模型没有带出来，且线上
/// 这两个页型的分页下 `xb_page_sub` 一直是空串，这里按「判不了就不拦」处理。
bool _pageSubPass(String pageSub, FilterItem item) {
  if (pageSub.isEmpty || pageSub == 'zhengdian' || pageSub == 'maochao') {
    return true;
  }
  final platforms = item.platforms;
  if (pageSub == 'tb' || pageSub == 'jd') {
    return platforms == pageSub || platforms == 'tb_jd';
  }
  return platforms == pageSub;
}

/// 首页/推送的板块 token：首页的推送路径把三个 token 一起递进去。
const List<String> kHomeScopes = <String>['主列表', '首页'];
const List<String> kHomePushScopes = <String>['推送', '主列表', '首页'];

/// 分类页范围 token：网站取 `document.title` 按 `-` 切段
/// （如「赚客吧-线报酷」→ `分类页:赚客吧`、`分类页:线报酷`）。
List<String> categoryScopes(String pageTitle) {
  final scopes = <String>['主列表', '分类页'];
  for (final segment in pageTitle.split('-')) {
    final name = segment.trim();
    if (name.isEmpty) continue;
    final token = '分类页:$name';
    if (!scopes.contains(token)) scopes.add(token);
  }
  return scopes;
}

/// `fanwei` 是否命中当前板块 token（含「分类页:」的宽松前缀命中）。
bool _scopeMatches(String scopeField, List<String> scopes) {
  final trimmed = scopeField.trim();
  if (trimmed.isEmpty) return true; // 空 = 全板块
  final mappedTokens = scopes.map(XbTaxonomy.scopeToken).toList();
  for (final rawWord in splitWords(trimmed)) {
    final word = XbTaxonomy.scopeToken(rawWord);
    for (final token in mappedTokens) {
      if (word == token) return true;
      if (!token.startsWith('分类页:')) continue;
      final pageName = token.substring(4);
      if (word.startsWith('分类页:')) {
        final name = word.substring(4);
        if (name.isNotEmpty && pageName.startsWith(name)) return true;
      } else if (pageName.startsWith(word)) {
        return true;
      }
    }
  }
  return false;
}

/// 频道判定：优先按 `cateid`（10 = 微博线报，30 = 好单线报），
/// 回退按 catename 前缀。
String _channelOf(FilterItem item) {
  switch (item.cateId) {
    case 10:
      return 'weibo';
    case 30:
      return 'haodan';
  }
  final name = item.effectiveCategory;
  if (name.startsWith('微博线报')) return 'weibo';
  if (name.startsWith('好单线报')) return 'haodan';
  return '';
}

/// `xbh_channel_split`：「微博线报-标签-平台」→ 中段标签 + 尾段平台。
({String category, String mall}) _channelSplit(
  String catename,
  String channel, {
  String catPrefix = '',
}) {
  final prefix = catPrefix.isNotEmpty
      ? catPrefix
      : (channel == 'weibo' ? '微博线报-' : (channel == 'haodan' ? '好单线报-' : ''));
  if (prefix.isEmpty || !catename.startsWith(prefix)) {
    return (category: '', mall: '');
  }
  final rest = catename.substring(prefix.length);
  final index = rest.lastIndexOf('-');
  if (index < 0) return (category: rest, mall: '');
  return (category: rest.substring(0, index), mall: rest.substring(index + 1));
}

/// `xb_config` 解析：先按严格 JSON 试（服务端下发的两种形态都是合法 JSON），
/// 失败再退回对象字面量解析（用于跳过 `xbquick` 这类裸变量行）。
List<FilterRule> _parseConfig(String? raw) {
  if (raw == null || raw.isEmpty) return const <FilterRule>[];

  Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    decoded = null;
  }
  if (decoded is List) return _ruleList(decoded);
  if (decoded is Map) return _ruleList(decoded.values.toList());

  return _parseConfigLiteral(raw);
}

List<FilterRule> _parseConfigLiteral(String body) {
  final rules = <FilterRule>[];
  void visit(String text) {
    var index = 0;
    while (true) {
      final open = text.indexOf('{', index);
      if (open < 0) break;
      final end = _balancedEnd(text, open, '{', '}');
      if (end < 0) break;
      final inner = text.substring(open + 1, end);
      if (_statusField.hasMatch(inner)) {
        final rule = FilterRule.fromJsObjectLiteral(inner);
        if (rule != null) rules.add(rule);
      } else {
        visit(inner); // 外层包裹对象（如 {"zdmdefault":{...}}）
      }
      index = end + 1;
    }
  }

  visit(body);
  return rules;
}

List<FilterRule> _ruleList(Object? source) {
  if (source is! List) return const <FilterRule>[];
  final rules = <FilterRule>[];
  for (final entry in source) {
    if (entry is Map)
      rules.add(FilterRule.fromJson(Map<String, dynamic>.from(entry)));
  }
  return rules;
}

List<String> _stringList(Object? source) {
  if (source is! List) return const <String>[];
  return source.map((e) => e?.toString() ?? '').toList();
}

/// 网站的 `Number(cfg.status)` / `Number(leg.kw)` 口径（会做数值转换，
/// 和规则行的 `Status !== 1` 严格比较不一样）。
int _numericFlag(Object? value) {
  if (value is num) return value.toInt();
  if (value == null) return 0;
  return num.tryParse(value.toString())?.toInt() ?? 0;
}

/// 取 `name=` 右侧的原始字面量（引号串或配对的花括号/方括号），找不到 → null。
String? _rawAssignment(String script, String name) {
  final match = RegExp('${RegExp.escape(name)}\\s*=').firstMatch(script);
  if (match == null) return null;
  final start = match.end;
  if (start >= script.length) return null;

  final first = script[start];
  if (first == '"' || first == "'") {
    final buffer = StringBuffer();
    var index = start + 1;
    while (index < script.length) {
      final char = script[index];
      if (char == r'\' && index + 1 < script.length) {
        buffer.write(script[index + 1]);
        index += 2;
        continue;
      }
      if (char == first) return buffer.toString();
      buffer.write(char);
      index++;
    }
    return null;
  }
  if (first == '{' || first == '[') {
    final end = _balancedEnd(script, start, first, first == '{' ? '}' : ']');
    if (end < 0) return null;
    return script.substring(start, end + 1);
  }
  // 裸数字/标识符（`window.xb_guanzhu_poll_on=1` 这类开关）。
  final bare = RegExp(r'[A-Za-z0-9_$.]+').matchAsPrefix(script, start);
  return bare?.group(0);
}

/// 读一个裸数值开关（非数值 → null，对应网站的 `Number(x)` 失败）。
int? _intFlag(String? raw) {
  if (raw == null) return null;
  return num.tryParse(raw.trim())?.toInt();
}

/// 读一个引号串（`_rawAssignment` 已去掉引号；这里是给"可能没写"的字段兜底）。
String _stringLiteral(String? raw) => raw?.trim() ?? '';

/// 解析 `name=` 右侧的 JSON 字面量（非 JSON → null）。
Object? _decodeAssignment(String script, String name) {
  final raw = _rawAssignment(script, name);
  if (raw == null) return null;
  try {
    return jsonDecode(raw);
  } on FormatException {
    return null;
  }
}

/// 从 [start] 处的 [open] 找到配对的 [close]，考虑引号与转义。
int _balancedEnd(String source, int start, String open, String close) {
  var depth = 0;
  String? quote;
  var escaped = false;
  for (var index = start; index < source.length; index++) {
    final char = source[index];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (char == r'\') {
      escaped = true;
      continue;
    }
    if (quote != null) {
      if (char == quote) quote = null;
      continue;
    }
    if (char == '"' || char == "'") {
      quote = char;
      continue;
    }
    if (char == open) {
      depth++;
    } else if (char == close) {
      depth--;
      if (depth == 0) return index;
    }
  }
  return -1;
}
