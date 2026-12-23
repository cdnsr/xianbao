# 线报酷 (new.xianbao.fun) 接口分析报告

> 生成时间：2026-07-11
> 分析方式：HTTP 请求 + HTML/JS 源码解析

---

## 一、站点技术栈

| 项目 | 值 |
|---|---|
| CMS | Z-BlogPHP |
| 主题 | xianbao_theme |
| 用户插件 | mochu_us |
| 渲染方式 | 服务端渲染 (SSR) + Web Worker 轮询刷新 |
| 域名白名单 | new.xianbao.fun, new.ixbk.net, new.ixbk.fun, news.xianbao.fun, news.ixbk.net, news.ixbk.fun |

---

## 二、接口清单

按 AGENT.md 优先级排序：JSON API > XHR/Ajax > HTML 解析 > 局部 WebView。

### 1. 文章列表（首页 / 分类页 / 搜索页）

**类型：SSR HTML 解析（第二优先级）**

| 项 | 值 |
|---|---|
| URL（首页） | `GET /` （第 1 页） |
| URL（分页） | `GET /page/{n}/` （n = 2, 3, ... 2980） |
| URL（分类） | `GET /category-{slug}/` 或 `GET /category-{slug}/page/{n}/` |
| URL（搜索） | `POST /zb_system/cmd.php?act=search`，body `q={关键词}`，302 跳转到搜索结果页 |
| Content-Type | `text/html; charset=utf-8` |
| 缓存 | 首页由 Xianbaoku Cache 生成，约 1 分钟刷新 |

**列表项 HTML 结构：**

```html
<li class="article-list">
  <span class="figure cg30"></span>
  <p class="title">
    <time class="badge red" datetime="2026-07-11" title="2026-07-11 15:55">15:55</time>
    <span class="badge com"><i class="iconfont icon-comment"></i>0</span>
    <a href="/haodan/6614199.html"
       title="乐百氏天然矿泉水360ml*24瓶 23.9元"
       data-catename="好单线报-饮料-淘宝"
       data-content="23.9一箱 乐百氏天然矿泉水360ml*24瓶"
       data-comments="0"
       data-louzhu="发报员Z">
      乐百氏天然矿泉水360ml*24瓶 23.9元
    </a>
  </p>
</li>
```

**可提取字段（data-* 属性）：**

| 字段 | 属性 / 标签 | 说明 |
|---|---|---|
| 文章 URL | `a@href` | 相对路径，如 `/haodan/6614199.html` |
| 标题 | `a@title` | |
| 分类 | `a[data-catename]` | 如 "好单线报-饮料-淘宝" |
| 摘要 | `a[data-content]` | 文案内容 |
| 评论数 | `a[data-comments]` | |
| 发布时间 | `time@datetime` + `time@title` | datetime=日期, title=日期时间 |
| 楼主 | `a[data-louzhu]` | 发报员 |

**分页 HTML 结构：**

```html
<div class="pagebar">
  <div class="nav-links">
    <span class="page-numbers current">1</span>
    <a class="page-numbers" href="/page/2/">2</a>
    <a class="page-numbers" href="/page/3/">3</a>
    <span class="next"><a href="/page/2/">下一页</a></span>
    <a class="page-numbers" href="/page/2980/">尾页</a>
    <label>共 2980 页</label>
  </div>
</div>
```

分页规律：`/page/{n}/`，总页数从 `.pagebar` 中提取。

> **主列表必须限定在 `div.listbox` 里（2026-10-11）**：侧栏的「全站排行榜 / 精选」
> 用的是**同一套** `li.article-list` 标记（首页 7 组、分类页 11 组，每组 10 条），
> 直接 `document.querySelectorAll('li.article-list')` 会把 ~70 条无关热榜混进列表。
> 搜索页尤其致命：**关键词无命中时主列表是空的**（只剩
> `<div class="search-empty">没有找到…</div>`），此时这 70 条热榜就成了「全部搜索结果」。
> 取值见 `lib/models/article.dart` 的 `_listScope()`。

> **分类页分页另走一套格式（2026-09 改版）**：分类页的下一页链接是
> `/category-{slug}/{n}/`（如 `/category-haodan/2/`），**不是**首页那套
> `/category-{slug}/page/{n}/`。旧地址现在不会报错，而是安静地给出错的内容：
>
> | 地址 | 结果 |
> |---|---|
> | `/category-haodan/2/` | 正常，100 条 |
> | `/category-haodan/page/2/` | 0 条 |
> | `/category-guanzhu1/page/2/` | 静默返回**第 1 页**内容（列表会无限重复首页） |
>
> 取路径见 `lib/services/http_client.dart` 的 `categoryPagePath()`。

> **别用 `Accept-Encoding: identity`（2026-10-11）**：列表页 HTML 未压缩约 220KB，
> gzip 后只有 ~42KB。`dart:io` 默认会协商 gzip 并自动解压，显式要求 `identity`
> 等于把每个页面的下载量放大 5 倍。

---

### 2. 实时推送 JSON API（自动刷新）

**类型：JSON API（第一优先级）**

| 项 | 值 |
|---|---|
| URL | `GET /plus/json/push.json` |
| Content-Type | `application/json` |
| 用途 | Web Worker 轮询获取最新推送文章，用于首页自动刷新 |
| 轮询间隔 | 5 秒（`postjson.jiangeshijian=5`） |
| Worker | `/plus/worker.js?v=24011` |

**JSON 结构：**

```json
[
  {
    "id": 6614204,
    "title": "新鲜贝贝南瓜5斤 7.99元",
    "content": "7.99元！新鲜贝贝南瓜5斤 ",
    "content_html": "7.99元！...<br><a href=\"https://u.jd.com/91ta2WH\">...</a><br><img ...>",
    "datetime": "2026-07-11",
    "shorttime": "15:55",
    "shijianchuo": 1783756559,
    "cateid": "30",
    "catename": "好单线报-果蔬-京东",
    "comments": 0,
    "louzhu": "发报员Z",
    "louzhuregtime": null,
    "url": "/haodan/6614204.html"
  }
]
```

> **注意：** 此接口仅返回最新推送的少量文章（增量更新），不是完整分页列表。可用于首页"新文章提示"功能，但不能替代分页列表。

#### 2.1 用户筛选规则（2026-10 现行版）

> **两个已废弃的旧协议**：更早的 `listfilter(xindata, 11个字符串)` 只剩普通分类页的
> 推送 handler 里还在传参（对本账号实参是「显示标题=(.*)」，等于不筛）；2026-09
> 那版「页面级 `xb_config` 三分支 + 全局 `["推送"]`」也已经被 20261001～20261008
> 的几次改动换掉了。**筛选配置现在不在页面 HTML 里**，而是页面用一条 `<script>`
> 单独拉下来的：

```html
<script defer src="/zb_users/theme/xianbao_theme/script/meta.php?type=index&pagination=1&zdmserver=1"></script>
```

`meta.php` 是 `Cache-Control: no-store` 的动态脚本，按账号下发，一次带全该页需要的
全部筛选信息。**同一个页面的查询串会改变响应内容**，App 必须照抄页面里那一份地址
（`lib/models/page_meta.dart` 的 `metaScriptPath()`），自己拼会拿到形状不同的配置：

| 地址差异 | 响应差异（实测） |
|---|---|
| 首页带 `zdmserver=1`（网站自己带的） | 不做主列表的客户端筛选（服务端已筛）、下发同一屏蔽词的 `title_pbc`；条目 `data-price` 由服务端补 |
| 首页不带 `zdmserver=1` | 内联「价格提取 IIFE + `xb_rows_pass` DOM 块」自己筛，同一个词落在 `category_pbc` |
| 分类页不带 `cate-name` | 推送的全局范围下发 `["推送"]`；带上（浏览器就是这么带的）则下发空串 |

**① 全局筛选** `window.xb_global_filter`（Ucenter「全局筛选」，服务端下推的那份）：

```json
{"status":0,"bankuai":[],"louzhuregtime":"","rows":[],"legacy":{"kw":0,"keywords":[],"fanwei":[]}}
```

- `status != 1` → 未启用，直接放行；
- `rows[]`：每行 `{fanwei,title_gjc,title_pbc,category_gjc,category_pbc,louzhu_gjc,louzhu_pbc,Miprice,Mxprice}`，
  `fanwei` 是该行生效的板块范围（空 = 全部）。**行间 OR**：条目被任一行通过才保留，
  全空行直通；预筛后没有任何行声明当前板块 → 本板块直通（避免板块规则互相清空）；
- **价格区间（20261001 新增）**：`Miprice`/`Mxprice` 现在**两条路径都校验**（旧的
  「SSR 列表不校验价格」不对称已取消）。无价条目在价格行放行；主列表条目没有
  `data-price` 时，网站会用 meta.php 内联的价格提取 IIFE 从标题补
  （`[¥￥]\s*(数) | (数)\s*元`，见 `priceFromTitle()`）；
- `legacy`：老键兜底，只在 `rows` 为空且 `kw == 1` 时生效，语义是"屏蔽"——`keywords`
  任一词命中标题/内容/楼主即移除，`fanwei` 非空时仅对 catename 以其为前缀的条目生效；
- `louzhuregtime`：楼主注册天数小于该值（可以是小数）→ 移除。

范围 token（`fanwei` 与当前页面的匹配口径）：

| 页面 | scope |
|---|---|
| 首页 | `主列表` / `首页` |
| 分类页 | `主列表` / `分类页` / `分类页:{标题各段}`（如「赚客吧-线报酷」→ `分类页:赚客吧`、`分类页:线报酷`） |
| 排行榜页 | `排行榜`（旧值 `热榜` 兼容） |
| 推送（首页） | `推送` / `主列表` / `首页`（三个一起递，见下） |
| 推送（分类页/频道页/关注页） | 服务端下发的是**空 token**，只有 `fanwei` 留空的行生效 |

`分类页:` token 支持前缀宽松命中（范围词 `微博` 命中 `分类页:微博线报`）。

**② 用户端全局列表筛选** `window.xb_global_fe_filter`（`20261001` 新增，只有
`status`/`rows`）：服务端零消费、纯浏览器本地过滤，**所有列表页（含频道页）都要过**，
与全局筛选并行生效。本账号没启用（变量不存在），App 按「有就叠加」实现。

**③ 页面级筛选** `window.xb_config`（分类页/频道页/关注页/首页各自的规则行），两条判定口径：

- **`xb_listfilter`（关注页/频道页/值得买三个分支）**：主列表与推送都用它。关注页分支
  按 价格 → 标题 → 分类（完整 catename）→ 商城（`platforms` 优先，回退 catename 尾段）
  → 楼主；频道页分支把 catename 拆「中段=分类 / 尾段=商城」，无价条目放行；值得买分支
  走 `data-type=smzdm`（商城名那一步网站把实参写反了，App 照搬了线上的方向）。
- **`xb_rows_pass`（首页推送守卫 `xb_json_guard`、首页内联 DOM 块）**：先按 `fanwei`
  是否覆盖 catename 挑行（一条都不覆盖 → 整条丢），**屏蔽词是全局否决**（任一行命中
  标题/分类/楼主的屏蔽词即丢），正向条件行之间 OR（至少一行完整通过）。与
  `xb_listfilter` 的"行间 OR"不是一回事。
- 形态既可能是数组 `[{...}]`，也可能是对象 `{"zdmdefault":{...}}`，两种都能吃；
- URL 带 `?k=&kp=&cate=&mall=&mip=&mxp=` 时脚本会**整份覆盖**成一行 `xbquick`
  （字段值是裸 JS 变量）。App 不带这些参数，解析时跳过这类裸变量行；
- 页面一旦带 `window.xb_page_flag`，网站就**跳过全局筛选**（`xb_global_mainfilter`
  见到它直接 return），只走这一层；
- **轮询开关** `window.xb_guanzhu_poll_on`：关注页不为 1 时 `xb_listfilter` 一行都不
  放行（游客那份 `xb_config` 是空对象，所以游客不受影响）；关注页推送也只在它为 1
  时才插。

**④ 频道守卫** `window.xb_channel_guard`（微博/好单频道页）：`{channel, cateId,
cateName, platformNames}`。子频道页（如 `/category-haodan-jd/`）cateId 与父频道相同
（都是 30），靠 `platformNames`（尾段等值命中）与 `cateName`（中段包含）再筛一层——
不加这一层，好单的淘宝/猫超推送会混进「好单线报-京东」页。

**⑤ 关注页召回守卫** `window.xb_guanzhu_recall`（只作用于**推送条目**）：

```json
{"keywords":["线报活动","赚客吧","新赚吧","小嘀咕","豆瓣线报"],"authors":[],"excludes":[],"operator":"OR"}
```

- 只用在推送上；SSR 列表已由服务端按同一条件召回，网站不会二次过滤；
- 匹配文本是「标题 + 分类名」直接拼接，再接换行 + 正文；`authors` 匹配楼主；
  `excludes` 任一命中即丢弃；
- 组合语义：`keywords` 与 `authors` 并存时 `AND` = 全部关键词命中且作者命中、
  `OR`/其他 = 任一命中；只有 `keywords` 时 `AND` = 全部、`OR` = 任一；全空 → 放行。

**⑥ 推送的全局筛选范围**由页面自己声明，写在 worker handler 里：

| 页面 | 调用 | 实际效果 |
|---|---|---|
| 首页 | `xb_global_jsonfilter(xindata, ["推送","主列表","首页"])` | 三个 token 都算 |
| 分类页/频道页/关注页 | `xb_global_jsonfilter(xindata, )` | 空 token（服务端占位没替换）→ 只有 `fanwei` 留空的行 |
| 值得买页 | 该页 handler 不调它 | 推送完全不过全局筛选 |

**关键词匹配方式（全站统一）**：按 `#` / `|` / `<br>` / 换行拆词，逐词做**字面量**
包含匹配（`indexOf`，大小写敏感，空词丢弃）。改版后正则已下线，词内的 `.` `?` `+`
等符号一律按普通字符处理。（旧版是 `RegExp`，大小写也不敏感。）

**页面级排除（20261002）**：站内搜索页（`/search.php` 与首页 quick 搜索 `/?k=`）与
楼主记录页（`/record/…`）不应用列表筛选；首页/分类页带搜索参数时同样跳过用户中心
筛选（`xb_search_mode`）。App 的搜索页本来就不筛，也没做楼主页。

**其他注意**：

- `li.article-list.top`（置顶）豁免主列表的两种筛选；
- 注册天数：网站两条路径口径不同（推送认 10 位秒级时间戳，DOM 只认 `2014-2-11`
  这类日期串）；App 两边都认 10 位时间戳（线上 DOM 不会出现这种值）；
- **已知未实现**：普通分类页推送 handler 里那句带实参的 `listfilter(xindata, …)`
  （老协议的「屏蔽分类/楼主/标题/内容/注册天数」）。本账号的实参是
  「显示标题=(.*)」，等于不筛；要移植得先解析带转义的位置实参，收益极低，暂缓。

Flutter 侧实现：引擎在 `lib/models/site_filter.dart`，meta 解析与判定在
`lib/models/page_meta.dart`，接线在 `lib/services/api_service.dart`。

---

### 3. 排行榜 JSON API

**类型：JSON API（第一优先级）**

| 接口 | URL | 缓存 |
|---|---|---|
| 一小时排行 | `GET /plus/json/rank/yixiaoshi-hot.json` | 5 分钟 |
| 三小时排行 | `GET /plus/json/rank/sanxiaoshi-hot.json` | 10 分钟 |
| 六小时排行 | `GET /plus/json/rank/liuxiaoshi-hot.json` | 60 分钟 |
| 十二小时排行 | `GET /plus/json/rank/shierxiaoshi-hot.json` | 60 分钟 |
| 猜你喜欢 | `GET /plus/json/rank/guesslike.json` | 30 分钟 |

JSON 结构与 push.json 相同。

---

### 4. 文章详情

**类型：SSR HTML 解析（第二优先级）**

| 项 | 值 |
|---|---|
| URL | `GET /{category}/{id}.html` |
| 示例 | `GET /haodan/6614199.html` |
| Content-Type | `text/html; charset=utf-8` |

**正文 HTML 结构：**

```html
<article class="art-main br mb sb">
  <div class="art-head mb">
    <h1 class="art-title">乐百氏天然矿泉水360ml*24瓶 23.9元</h1>
    <div class="head-info">
      <span class="author"><a href="/record/haodan/发报员Z.html">发报员Z</a></span>
      <time class="time" datetime="2026-07-11" title="2026-07-11 15:55:20">2026年07月11日 15:55</time>
      <span class="comment">0</span>
      <span class="report">举报</span>
    </div>
  </div>
  <div class="art-content">
    <div class="article-content">
      23.9一箱 <br>
      乐百氏天然矿泉水360ml*24瓶<br>
      https://m.tb.cn/h.RAuPQcQ<br>
      <img src="..." />
    </div>
  </div>
</article>
```

**可提取字段：**

| 字段 | 选择器 | 说明 |
|---|---|---|
| 标题 | `h1.art-title` | |
| 作者 | `span.author a` | |
| 发布时间 | `time.time@title` | 完整时间 "2026-07-11 15:55:20" |
| 正文 | `div.article-content` | 含 `<br>`, `<a>`, `<img>` 等富文本 |
| 评论数 | `span.comment` | 数字 |

#### 4.1 收藏按钮（文章页）

**类型：JSON（POST 表单）**

| 项 | 值 |
|---|---|
| 开关收藏 | `POST /zb_users/plugin/mochu_us/function_user.php?act=addshoucang` |
| 参数 | `id`（文章 ID）+ **`csrfToken`（会话令牌，必须）** |
| 回包 | `{"code":0,"msg":"收藏成功","size":1}` 已收藏 / `{"code":2,"msg":"取消成功","size":0}` 已取消 / `{"code":1,"msg":…}` 出错 |
| 按钮状态 | `POST …/function_user.php?act=article_cache`，`{id, buts:'true'}` → `{code:0, buts:"<div>…<button …>收藏 \\| 0</button></div>"}`（**不要令牌**） |

> **2026-11 变更**：`addshoucang` 开始校验 csrf 令牌。不带令牌时回
> `{"code":1,"csrf_expired":1,"msg":"网页已过期，请手动刷新整个页面！"}`——这就是
> App 里「点收藏提示网页已经过期」的原因（登录态本身是好的）。令牌取法见 7 节
> 的「csrf 令牌」行，与用户中心是同一个；`csrf_expired` / 「网页已过期」要当作
> 「换令牌重试」，**不能**当成掉登录（两者错误码都是 `code: 1`）。

---

### 5. 评论

**类型：SSR HTML 解析（列表）+ POST 表单（发评论）**

#### 5.1 评论列表

评论直接嵌入在文章详情页 HTML 中（SSR），非 Ajax 加载。

```html
<div class="comment-list">
  <div class="title">评论列表</div>
  <div class="ul">
    <div class="li transition">
      <span class="louzhutoux"></span>
      <div class="clbody">
        <div class="cinfo clearfix">
          <span class="author">白菜<span class="level-mark level-louzu">楼主</span></span>
          <span class="c-time">2026-07-11 15:39:29</span>
          <span class="c-ip">广东</span>
        </div>
        <div class="c-neirong">
          https://m.tb.cn/h.RBCc0Y8
          <!-- 点评（嵌套回复） -->
          <div class="c-dianping">
            <span class="dianpingming">白菜</span>
            <span class="dianpingshijian">2026-07-11 15:39:34</span>
            <div class="dianpingneirong">打不开的复制...</div>
          </div>
        </div>
      </div>
    </div>
  </div>
</div>
```

**评论字段：**

| 字段 | 选择器 |
|---|---|
| 作者 | `.author`（首层文本节点） |
| 楼主标记 | `.level-mark` |
| 时间 | `.c-time` |
| 地区 | `.c-ip` |
| 内容 | `.c-neirong`（首层文本节点） |
| 点评/回复 | `.c-dianping` > `.dianpingming`, `.dianpingshijian`, `.dianpingneirong` |

> 无评论时 `.comment-list` 有 `style="display:none;"`。

#### 5.2 发评论

**类型：POST 表单（需要 Cookie 登录状态）**

| 项 | 值 |
|---|---|
| URL | `POST /zb_system/cmd.php?act=cmt&postid={文章ID}&key={key}` |
| Key 来源 | 文章详情页 form action 中的 `key` 参数 |
| Content-Type | `application/x-www-form-urlencoded` |

**表单字段：**

| 字段 | 说明 |
|---|---|
| `inpId` | 文章 ID |
| `inpRevID` | 回复目标评论 ID（0=新评论） |
| `inpName` | 用户名（隐藏，已登录时自动填充） |
| `inpEmail` | 邮箱（隐藏） |
| `inpHomePage` | 主页（隐藏） |
| `txaArticle` | 评论内容 |

> 发评论依赖登录 Cookie，且 key 是每篇文章唯一的防 CSRF token。
> 根据 AGENT.md 第三优先级，发评论建议使用局部 WebView。

---

### 6. 登录

**类型：JSON API + 验证码图片（App 已原生实现）**

#### 6.1 独立登录页

| 项 | 值 |
|---|---|
| 页面 URL | `GET /login.html` |
| 登录 API | `POST /zb_users/plugin/mochu_us/cmd.php?act=verify` |
| 验证码图片 | `GET /zb_users/plugin/mochu_us/function/yanzhengcode.php?r={random}` |
| 密码加密 | MD5（前端 `md5.js`） |

**请求参数：**

```
username  : 用户名
password  : MD5(明文密码)
vercode   : 验证码计算结果
savedate  : 保持天数（默认 30）
```

**响应：**

```json
{ "code": "1", "msg": "..." }
// 或
{ "code": "2", "msg": "...", "href": "跳转URL" }
// 或 code != "1" && code != "2" → 登录成功，刷新页面
```

#### 6.2 内嵌登录（弹窗）

| 项 | 值 |
|---|---|
| API | `POST /zb_users/plugin/mochu_us/cmd.php?act=themelogins` |
| 参数 | `username`, `password`(MD5), `savedate` |
| 注意 | 此接口无验证码，但可能仅在特定页面可用 |

> App 现在是原生登录：验证码图直接 `Image.memory` 显示，登录走同一接口，
> Cookie 由持久化 CookieJar 落盘（见第 7 节）。注册 / 忘记密码 / 微信登录
> 仍用系统浏览器打开网站页面。

---

### 7. 用户中心

用户中心是 mochu_us 插件的 SPA（`/Ucenter` 只是个壳），页面与数据分三处：

> **2026-11-25 再次改版（v1.5.17 适配）**：`src/views/*.php` 视图片段已整体移除
> （一律 302 → 404），新版 Vue 壳页把会话信息与菜单内联在
> `window.__UC_BOOT__`，页面数据改走 JSON：
> - 首页看板：`POST json/Get.php`，body `act=IndexBoard` → `{data:{giod,coll_count,comment_count,signed,notice,tui,loginlog…}}`
> - 用户资料/等级/头像：壳页 `GET /Ucenter` 的 `__UC_BOOT__.user`（`id/name/level/levelName/vipLevelName/isvip/avatar`）与 `csrf`
> - 设置当前值：`POST json/shezhi_fun.php?type=formget`（query 带 type）→ `{meta:{…}}`，键名与旧表单字段一致
> - 流水：`POST json/List.php`，`act=LiuShuiList`（积分流水，字段 `Cent/Act/State/Time/Bei/Orn`）/ `act=ChongList`（充值记录，字段 `Val/Code/Ober/State/Beis`）
> - 邮箱绑定：`bangemail_isemail` → `bangemail_pstcode`（发码，`code:4044` 表示冷却中）→ `bangemail_vfcode`；解绑同理 `Jieemail_*`
> - 筛选规则行仍走 `json/userfilter_fun.php`：`list` 返回旧字段结构、`edit_html` 仍返回旧 HTML 表单，App 的规则行/编辑器继续可用
> - 设置页与排行榜单/历史页的原生表单不再复刻，App 内改用内置 WebView 打开 `/Ucenter#/<路由>`（`Shezhi_jiben`、`Shezhi_zhuanlian`、`bangdanfilter`、`Shaixuan_history`…）


> 2026-11 起壳页换成了 Vue 打包产物（`/zb_users/plugin/mochu_us/art/assets/index-*.js`，
> 会话信息在 `window.__UC_BOOT__` 里），但**下面的片段/JSON 接口没变**，App 仍然
> 直接调它们；唯一受影响的是 csrf 令牌的取法（见下表）。

| 用途 | 接口 | 说明 |
|---|---|---|
| 页面片段 | `POST /zb_users/plugin/mochu_us/src/views/<View>.php` | 表单 `{v: '3.70', routs}`，返回 HTML 片段（首页统计、Nav、各设置页表单、流水表格） |
| 分页表格 | `POST /zb_users/plugin/mochu_us/json/List.php` | `{csrfToken, act, page, limit}` → `{code, count, data[]}`；act：`CollList`/`CommentList`/`GongDanList`/`BuyPostList`/`TongZhiXiList` |
| 写操作 | `POST /zb_users/plugin/mochu_us/json/{Get,userfilter_fun,shezhi_fun}.php` | 见下 |
| csrf 令牌 | `GET /zb_users/plugin/mochu_us/json/csrf.php` → `{code:0,data:"<32 位>"}` | 会话级，用户中心与文章页收藏共用。**2026-11 变更**：旧的 `/Ucenter` 内联 `basecrsfcode:'…'` 已移除，壳页改成 `window.__UC_BOOT__={…,"csrf":"…"}`（兜底可读这里）。未登录回 `code: 100`，令牌也可能是 32 个 0 |

**关键接口**

- 首页统计：`views/index.php` 的四张卡片（`账号级别` / `积分` / `收藏文章` / `评论总数`），
  形如 `<div class="layui-card-header">积分：<span><a>充值</a></span></div>
  …<p class="layuiadmin-big-font level">668</p>`；公告在 `.gonggao`。
- 头像/昵称/等级：`views/Nav.php` 的 `img.nav-avatar` 与 `.usernav`（`span.viple0`＝等级名，
  后面紧跟昵称）。
- **未登录时这两个片段返回的是「温馨提示：您的登陆已到期」**（`.posttips`），不是 4xx ——
  App 靠它把「掉登录」与「页面没数据」区分开（`ucenterSessionExpired`）。
- 登录：`POST /zb_users/plugin/mochu_us/cmd.php?act=verify`
  （`username` / `password`(MD5) / `vercode` / `savedate`），验证码图
  `GET …/function/yanzhengcode.php?r=<random>`；退出 `GET …/cmd.php?act=logout`。
  回包 `code=1` 出错、`code=2` 需跳转（带 `href`）、其余为成功；
  **登录是 302，请求要 `followRedirects: false` 才能把 Set-Cookie 交给 CookieManager**。
- 每日签到：签到 `POST …/mochu_us/cmd.php?act=qiandao`（**无参数、不需要 csrfToken**，
  线上实测：成功 `{"code":0,"msg":"签到成功…奖励21积分！","giod":"709"}`；今天已签
  `{"code":1,"msg":"你今天签过到啦！"}`）。状态接口 `POST json/Get.php {csrfToken,
  act:'MemTs'}` → `{code:0,data:{giod,qian,gong}}`，**令牌过期时回
  `{"code":1,"msg":"网页已过期，请手动刷新整个页面！"}`**（App 收到这条会自动刷新令牌重试）。
  **App 静默完成，不再有签到菜单**：启动时若已是登录态、以及登录成功后，各补当天这一签；
  **直接调签到接口、不看状态接口**（状态接口的 `qian` 方向从脚本判断不出来，当闸门会
  导致该签的时候不签；签到接口本身幂等）。成功与「已签过」都不提示，只有真失败才在
  屏幕中间弹一次 tip，且**同一天只弹一次**（详见 `lib/services/check_in_service.dart`）。
- 规则行与筛选页（**各页接口不一样，别照抄 channel**）：
  - `POST json/userfilter_fun.php`，`channel` ∈ `guanzhu1..3`（我的关注① ② ③）/
    `shouye`（首页）/`douban`/`weibo`/`haodan`/`global`（全局·服务端）/
    `globallist`（全局·用户端）/`bangdan`（排行榜，**整表单页**）；
    act = `list`/`edit_html`/`switchs`/`deldata`/`selectdel`/`edit_save`。
  - **值得买监控词是独立端点** `POST json/zhidemaifilter_fun.php`（act 同上，但
    **不带 channel**，带了会被服务端拒为「频道参数错误」）。
  - **排行榜单筛选不是规则行表格**：一张表单铺当前配置，提交整表序列化
    （隐藏字段 `act=edit_save`/`channel=bangdan`/`id`/`csrfToken` 在片段里）；
    保存成功后网站会再拉一次 `act=list` 把新行 id 回写进表单，避免重复提交产生多行。
  - `edit_html` 返回**服务端渲染的表单**，App 解析字段后原生渲染并按原名回传；
    标签只取 `.layui-form-label` 的**直接文本**（网站把说明塞在标签内的 `<span>`
    里，整段 text 会带出长说明），字段没有标签时退到 `title`/`placeholder`。
- 基本设置 6 页 + 商品转链 3 页 + 排行榜单筛选：`POST json/shezhi_fun.php?type=<filter>
  &csrfToken=…`（转链是 `zhuanlian_taobao|jingdong|pinduoduo`，排行榜单走
  `userfilter_fun.php`），body 就是页面表单字段（`meta_*`）；当前值在对应
  `views/*.php` 片段里。
- 历史筛选数据查看（`views/Shaixuan_history.php`）：**只读**页，把旧配置按
  「中文标签 + 小字键名 + 值」铺出来，没有提交入口；App 解析成原生只读列表并可复制。
- 资料/头像/密码/绑定：`json/Get.php`，act = `postdata`（资料）/`UserImgList`+`UserImgSave`
  （头像）/`newpassword`（改密，字段 `pass`/`newpass`/`newpass_s`）/`bangemail_isemail`+
  `bangemail_vfcode`（绑邮箱）/`Jieemail_isemail`+`Jieemail_vfcode`（解绑）/`commDel`
  （删评论）/`GongDanClose`（关工单）/`CollDel`（取消收藏）。
- 流水账单：`views/Liushuilist.php` 里的服务端 HTML 表格。

**登录态与 Cookie（App 侧）**：登录改成原生之后，会话由 `HttpClient` 的**持久化 CookieJar**
（`PersistCookieJar`，`main()` 里初始化）承载，重启仍在；老版本留在 WebView Cookie 存储里的
会话由 `CookieBridge.migrateFromWebView()` 一次性搬迁。`checkLoginState()` 返回
`bool?`（null = 网络异常/未知），只有确定未登录才清会话，避免离线冷启动被静默登出。

Flutter 侧实现：`lib/services/ucenter_service.dart`（接口）、`lib/models/ucenter*.dart`
（片段与表单解析）、`lib/pages/profile/*`（页面）、`lib/pages/login/login_page.dart`（原生登录）。

### 7.1 尚未原生化（下一轮）

- **推送设置**：独立插件 `POST /zb_users/plugin/xbpush/api/channel.php`（act：`list`/`edit_save`/
  `test`/`diagnose`/`preview`/`log_list`/`log_clear`/`rulestats`/`rsskey`/`import`…），19 种渠道。
  目前 App 内用**内置页面查看器**（`UcenterViewPage`，加载前把 Cookie 同步进 WebView）
  打开，不再跳浏览器。
- 支付类（积分充值、购买会员）与注册 / 忘记密码 / 微信 / QQ 绑定：仍需第三方流程，
  仍用系统浏览器打开。

### 8. 搜索

**类型：SSR HTML 解析**

| 项 | 值 |
|---|---|
| 提交方式 | `POST /zb_system/cmd.php?act=search` |
| 参数 | `q={关键词}` |
| 结果 | 302 跳转到搜索结果页，结构同首页列表 |
| 高亮 | 关键词被 `<em>` 标签包裹 |
| 分页 | 搜索结果页分页结构同首页 |

---

## 三、Cookie 机制

| 项 | 值 |
|---|---|
| Cookie 存储 | 浏览器标准 Cookie |
| 登录 Cookie | mochu_us 插件设置，`savedate` 控制有效期 |
| 共享需求 | 持久化 CookieJar（`PersistCookieJar`）承载会话，重启保持登录 |
| 实现 | `webview_flutter` Cookie 与 Dio CookieJar 互通 |

---

## 四、推荐数据获取方案

| 页面 | 方案 | 接口 |
|---|---|---|
| 首页列表 | HTML 解析 (package:html) | `GET /` 或 `GET /page/{n}/` |
| 首页实时刷新 | JSON API | `GET /plus/json/push.json`（轮询） |
| 文章详情 | HTML 解析 (package:html) | `GET /{category}/{id}.html` |
| 评论列表 | HTML 解析（详情页内） | 同文章详情 |
| 发评论 | 局部 WebView | `POST /zb_system/cmd.php?act=cmt` |
| 搜索 | HTML 解析 | `POST /zb_system/cmd.php?act=search?q={kw}` |
| 登录 | JSON API（原生表单） | `POST /zb_users/plugin/mochu_us/cmd.php?act=verify` |
| 用户中心 | 服务端片段 + JSON 控制器（原生页面） | 见第 7 节 |
| 排行榜 | JSON API（可选） | `GET /plus/json/rank/*.json` |

---

## 五、注意事项

1. **Referer 策略**：网站使用 `no-referrer`，图片等资源不会发送 Referer。
2. **域名白名单**：JS 中有域名检测，非白名单域名会强制跳转到 `new.xianbao.fun`。Flutter 的 WebView 中 URL 需保持在白名单域名内。
3. **首页缓存**：首页由服务端缓存生成，约 1 分钟更新一次。`push.json` 为实时增量数据。
4. **验证码**：登录需要图形验证码（计算题），App 下载图片后由用户填答案。
5. **防 CSRF Key**：发评论需要文章详情页中的 `key` 参数，每次请求不同。
6. **csrfToken**：用户中心与文章页收藏的写操作要会话令牌，取 `json/csrf.php`
   （见 7 节）。令牌失效回「网页已过期…」（收藏接口另带 `csrf_expired: 1`），
   刷新令牌重试即可；掉登录回 `code: 100`（早期是 1001）。
7. **密码加密**：前端使用 MD5 加密密码后传输。
8. **搜索结果分页**：搜索结果页的 pagebar 中分页 URL 格式需实际验证。

---

## 六、2026-12 改版适配（v1.5.18）

网站 2026-12-03～12-10 又改了几处，App 已按现行线上行为对齐：

### 1. 列表页

- **总页数换了位置**：`<label>共 N 页</label>` 的文本挪到
  `<span title="共 2026 页">回车跳页</span>` 的 `title` 属性。只读文本会退回
  「可见页码的最大值」（5），无限滚动会在第 5 页停住。见
  `lib/models/article.dart` 的 `parsePageCountFromDocument()`。
- **条目新增字段**：`data-catename-v2`、`data-cate-label`、`data-cate`、
  `data-subcate`、`data-tags`、`data-renzheng`、`data-mall_name`、
  `data-category_name`。`data-catename` 仍是旧三段串（平台条目可能没有）。
- **慢慢买** `/category-manmanmai/` 的条目是 `data-type="manmanmai"`，链接直接
  指向 `cu.manmanbuy.com`（不是站内文章），App 现在用系统浏览器打开外站条目。

### 2. 推送 JSON

- `catename` 升级成「频道-顶层-商城」，旧三段串在 `catename_legacy`；
  站点自己的分类/范围/频道判定一律取 legacy（没有才回退 catename）。
- 新增 `cate_label`、`catename_v2`、`cate`、`subcate`、`tags`、`renzheng`。
- 平台推送（`push_19.json` 值得买 / `push_32.json` 慢慢买）没有
  `datetime`/`shorttime`，只有秒级 `posttime`；App 按 `new Date(posttime*1000)`
  现算日期时间。

### 3. 筛选引擎

- **关键词拆词**：先按 `#` / `|` / `<br>` / 换行分组，组内按空白拆词；
  组内「且」、组间「或」，大小写不敏感（2026-11 起）。
- **标题作用域**：规则行 `title_scope`（`all`/`split`）与「标题:」「内容:」
  前缀，标题/内容分开比。
- **商城维度**：`mall_gjc`/`mall_pbc` 在主列表与推送两条路径都生效。
- **认证商家**：`louzhu_pbc` 里的「认证商家」对应条目 `data-renzheng=1`。
- **内容词表**：`window.xb_uc_tax_map`（标签 ↔ `cate`/`subcate` 令牌）与
  `window.xb_uc_tax_scope_map`（`分类页:食品` → `分类页:食品饮料`）随 meta 下发，
  分类规则和范围 token 都按它归一。
- **平台分支**：`smzdm` 与 `manmanmai` 共用平台判定；商城名方向按 2026-12 修正后
  的 `xb_kwHit(规则.mall_name, 条目.mall_name)`。
- **误导信号**：首页 meta 的 JSON 守卫 helper（`xb_global_rowpass_json`）现在也会
  出现 `window.xb_rows_pass(rows, …)`；判断「主列表是否内联 DOM 块」必须同时看
  `#mainbox .new-post .article-list`，否则会把首页主列表误按页面规则再筛一遍。
- **频道守卫**：`xb_channel_guard` 新增 `catPrefix`，优先于按 `channel` 推导的前缀。

### 4. 用户中心

- 网站新增「慢慢买监控词」：独立端点
  `POST json/manmanmaifilter_fun.php`（act 同上，不带 `channel`），App 筛选设置已加。
- 规则编辑表单新增联动隐藏域：`uf_scope`（all/split）→ `xb_title_scope`，
  `uf_src`（site/zdm/mmb…）→ `source`；原生渲染时必须同步，否则保存的是旧值。
- **CSRF 自愈**：cookie jar 里残留失效的 `PHPSESSID` 时，`csrf.php` 会发一个永远
  验不过的令牌（写接口一直回「网页已过期」）。App 现在遇到 `csrf_expired` 会先
  丢掉 `PHPSESSID`、重建会话，再换令牌重试一次。

### 5. 分类图标

- 新增 `assets/cateicon/32.png`（慢慢买），`figureAssetFor` 已收录 `cg32`。

---

## 七、2026-12-23 改版适配（v1.5.19）

网站 2026-12-21 发布《12 月更新汇总》，用户中心与分类图标又有调整，App 已同步：

### 1. 分类图标

- 主题样式新增 `cg33`（卡农社区）与 `cgfa`，本地补了
  `assets/cateicon/33.png` / `fa.png`，`figureAssetFor` 已收录。
- 首页/分类页里非频道条目的 `data-catename` 可能为空，分类名在
  `data-catename-v2`（如「卡农社区」「小嘀咕」）；图标类仍是 `figure.cgN`。

### 2. 用户中心菜单收拢

- 侧栏从 37 项收成 11 项：筛选合并为 `FilterHub`（频道筛选 / 全站筛选 / 屏蔽管理），
  推送合并为 `PushHub`（渠道 / 规则 / 设备托管 / 日志 / 更多设置），资产、内容、
  账号安全、外观偏好、转链设置各自成 Hub；旧路由仍由前端重定向。
- 新路由分组：`/grp-Tuisong/PushHub?pane=…`、`/grp-account/SecurityHub?pane=…`、
  `/grp-component/AssetHub?pane=…`、`/grp-Shezhi/AppearanceHub?pane=…`、
  `/grp-Zhuanlian/ZhuanlianHub?pane=…`、`/FilterHub?pane=…`、`/LegacyData?tab=…`。
- App 已补入口：筛选屏蔽里的「屏蔽管理」、推送中心的「设备托管 / 更多设置」、
  外观偏好的「主题外观设置 / 侧边栏目设置」、账号安全的「登录设备 / 令牌管理 /
  AI 设置与令牌」、我的资产的「用户提现」。
- **慢慢买频道下线**：`/category-manmanmai/` 301 到好单，`manmanmaifilter_fun.php`
  直接回「慢慢买频道已下线」；App 移除了慢慢买监控词入口（平台条目的历史解析保留）。

### 3. 接口变化

- **榜单筛选**：`userfilter_fun.php?channel=bangdan` 从整表单改成和频道筛选同一套
  规则行（`act=list/edit_html/edit_save/switchs/deldata`），App 改用规则行页。
- **工单关闭**：`Get.php act=GongDanClose` 的参数从 `id` 改为 `gid`；
  工单列表操作列 id 改为 `data-type-id="…"`，`UcenterTableRow.actionId` 两种都认。
- **规则开关**：`act=switchs` 的 `status` 网站现传 `1/0`，App 对齐。
- **改密会话**：`newpassword` 成功后网站会再调 `Get.php act=getpassadmin` 刷新会话，
  App 已补这一步。
- **值得买监控词**仍是独立端点 `zhidemaifilter_fun.php`（不带 channel），行为不变。
