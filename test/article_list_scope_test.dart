import 'package:flutter_test/flutter_test.dart';
import 'package:xianbao/models/article.dart';
import 'package:xianbao/models/category.dart';

/// One `<li class="article-list">` in the markup the site emits.
String _li(String href, String title) =>
    '''
<li class="article-list xb-st-chk">
  <span class="figure cg30"></span>
  <p class="title">
    <time class="badge red" datetime="2026-10-11" title="2026-10-11 00:23">00:23</time>
    <span class="badge com">0</span>
    <a href="$href" title="$title" data-catename="好单线报-饮料-淘宝" data-content="x">$title</a>
  </p>
</li>''';

/// The page shell: main list inside `div.listbox`, sidebar hot lists after it.
String _page({
  required String mainItems,
  String mainWrapper = '<div class="listbox">',
  String emptyNote = '',
  String sidebar = '',
}) =>
    '''
<!DOCTYPE html><html><head><title>搜索"矿泉水"-线报酷</title></head><body>
<div id="content" class="content container clearfix">
  <div class="main-col">
    <main id="mainbox" class="fl br mb sb">
      $mainWrapper
        <ul class="new-post">$mainItems</ul>
        $emptyNote
      </div>
    </main>
  </div>
  <aside id="sidebar" class="fr">
    <div class="rank-list bangdan sb mb">
      <div class="swiper r-swiper"><div class="swiper-wrapper">
        <div class="swiper-slide"><ul class="new-post">$sidebar</ul></div>
      </div></div>
    </div>
  </aside>
</div>
</body></html>''';

void main() {
  group('ArticleListItem.parseList list scope', () {
    test('ignores the sidebar hot lists (regression)', () {
      final html = _page(
        mainItems:
            _li('/haodan/1.html', '矿泉水一箱') + _li('/haodan/2.html', '矿泉水两箱'),
        sidebar:
            _li('/douban-pinzu/9.html', '小米内衣洗衣机') +
            _li('/weibo/8.html', '淘宝红包'),
      );

      final items = ArticleListItem.parseList(html);

      expect(items.map((a) => a.url), ['/haodan/1.html', '/haodan/2.html']);
    });

    test('a keyword with no hits parses to nothing, not to hot-list noise', () {
      final html = _page(
        mainItems: '',
        emptyNote: '<div class="search-empty">没有找到与「zzqqxx」相关的线报</div>',
        sidebar:
            _li('/douban-pinzu/9.html', '小米内衣洗衣机') +
            _li('/weibo/8.html', '淘宝红包'),
      );

      expect(ArticleListItem.parseList(html), isEmpty);
    });

    test('keeps working when the listbox class is renamed', () {
      final html = _page(
        mainItems: _li('/haodan/1.html', '矿泉水一箱'),
        mainWrapper: '<div class="listbox-new">',
        sidebar: _li('/douban-pinzu/9.html', '小米内衣洗衣机'),
      );

      expect(ArticleListItem.parseList(html).map((a) => a.url), [
        '/haodan/1.html',
      ]);
    });

    test('reads a category page whose listbox carries extra classes', () {
      final html = _page(
        mainItems: _li('/haodan/1.html', '矿泉水一箱'),
        mainWrapper: '<div class="listbox xb-t2">',
        sidebar: _li('/douban-pinzu/9.html', '小米内衣洗衣机'),
      );

      expect(ArticleListItem.parseList(html).length, 1);
    });
  });

  group('parsePageCount', () {
    test('reads the total from the pagebar', () {
      final html = '''
<div class="pagebar"><div class="nav-links">
  <span class="page-numbers current">1</span>
  <a class="page-numbers" href="/page/2/">2</a>
  <label>共 3 页</label>
</div></div>''';
      expect(ArticleListItem.parsePageCount(html), 3);
    });

    test('reads the total from the span title (2026-12 markup)', () {
      // 改版后「共 N 页」从文本挪进 `<span title="共 N 页">回车跳页</span>`，
      // 只看文本会退回可见页码的最大值（这里 5），无限滚动会在第 5 页停住。
      final html = '''
<div class="pagebar"><div class="nav-links">
  <span class="page-numbers current">1</span>
  <a class="page-numbers" href="/page/2/">2</a>
  <a class="page-numbers" href="/page/5/">5</a>
  <label><input type="text"><span title="共 2026 页">回车跳页</span></label>
</div></div>''';
      expect(ArticleListItem.parsePageCount(html), 2026);
    });

    test('defaults to a single page without a pagebar', () {
      expect(ArticleListItem.parsePageCount('<html></html>'), 1);
    });
  });

  group('ArticleListItem.fromPushMap (2026-12 push fields)', () {
    test('catename 回退到 catename_legacy', () {
      final item = ArticleListItem.fromPushMap({
        'url': '/weibo/1.html',
        'title': '某线报',
        'catename': '微博线报-美妆个护-淘宝',
        'catename_legacy': '微博线报-美妆-淘宝',
        'catename_v2': '微博线报-美妆个护-彩妆香水-淘宝',
        'cate': 'mzgh',
        'subcate': 'mzgh_caizhuang',
        'cate_label': '美妆个护 / 彩妆香水',
        'tags': '美妆',
      });
      expect(item.category, '微博线报-美妆-淘宝');
      expect(item.cate, 'mzgh');
      expect(item.subcate, 'mzgh_caizhuang');
      expect(item.cateLabel, '美妆个护 / 彩妆香水');
      expect(item.tags, '美妆');
    });

    test('平台推送没有 datetime/shorttime 时用 posttime 现算', () {
      final item = ArticleListItem.fromPushMap({
        'url': 'https://cu.manmanbuy.com/discuxiao_1.aspx',
        'title': '某商品 99元',
        'type': 'manmanmai',
        'price': 99,
        'posttime': 1783756559,
        'mall_name': '京东自营',
      });
      expect(item.date, isNotEmpty);
      expect(item.time, contains(':'));
      expect(item.isExternal, isTrue);
      expect(item.type, 'manmanmai');
      expect(item.mallName, '京东自营');
    });
  });

  group('ArticleListItem.parseList (2026-12 item fields)', () {
    test('读出 cate/subcate/tags/标签/认证商家等新属性', () {
      const html = '''
<div class="listbox"><ul class="new-post">
<li class="article-list">
  <span class="figure cg32"></span>
  <p class="title">
    <time class="badge red" datetime="2026-12-10" title="2026-12-10 14:52">14:52</time>
    <a href="https://cu.manmanbuy.com/discuxiao_1.aspx" title="某商品 99元"
       data-type="manmanmai" data-catename-v2="慢慢买-电脑数码-智能设备-京东自营"
       data-cate-label="电脑数码 / 智能设备" data-cate="dnshuma"
       data-subcate="dnshuma_zhineng" data-tags="数码"
       data-mall_name="京东自营" data-category_name="" data-price="99"
       data-louzhu="某个楼主" data-renzheng="0">某商品 99元</a>
  </p>
</li>
</ul></div>''';
      final item = ArticleListItem.parseList(html).single;
      expect(item.tags, '数码');
      expect(item.cate, 'dnshuma');
      expect(item.subcate, 'dnshuma_zhineng');
      expect(item.cateLabel, '电脑数码 / 智能设备');
      expect(item.catenameV2, '慢慢买-电脑数码-智能设备-京东自营');
      expect(item.mallName, '京东自营');
      expect(item.type, 'manmanmai');
      expect(item.renzheng, '0');
      expect(item.isExternal, isTrue);
      expect(item.figureAsset, 'assets/cateicon/32.png');
    });

    test('新分类图标 cg33（卡农社区）与 cgfa 都有本地资源', () {
      expect(ArticleListItem.figureAssetFor('cg33'), 'assets/cateicon/33.png');
      expect(ArticleListItem.figureAssetFor('cgfa'), 'assets/cateicon/fa.png');
    });
  });

  group('CategoryItem.parsePageTitle', () {
    test('reads the title the filter scopes are derived from', () {
      expect(
        CategoryItem.parsePageTitle(
          '<html><head><title>赚客吧-线报酷</title>'
          '</head></html>',
        ),
        '赚客吧-线报酷',
      );
    });
  });
}
