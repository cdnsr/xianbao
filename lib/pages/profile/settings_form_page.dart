import 'package:flutter/material.dart';

import 'ucenter_view_page.dart';

/// 一个基本设置页的描述。
///
/// 2026-11-25 网站改版后，设置页的字段结构与当前值都改成 Vue 单页应用里
/// 硬编码 + `shezhi_fun.php?type=formget` 的扁平 `meta`，旧 `views/Shezhi_*.php`
/// 表单片段已整体移除。原生复刻每个字段的成本高、网站再改一次又会失效，
/// 所以这里统一用内置 WebView 打开网站的对应路由（登录 Cookie 会同步过去）。
class UcenterSettingsSpec {
  /// 用户中心的哈希路由，如 `Shezhi_jiben`。
  final String route;

  /// 保存用的 `shezhi_fun.php?type=<type>`（保留给后续原生化时使用）。
  final String type;

  final String title;

  /// 入口页里的一行说明。
  final String description;

  const UcenterSettingsSpec({
    required this.route,
    required this.type,
    required this.title,
    this.description = '',
  });
}

/// 基本设置入口（外观偏好 / 顶部导航 / 侧边栏目 / 摸鱼 / 自定义 CSS / 自定义 JS）。
///
/// 2026-12 网站把这几页收进新版「外观偏好」页（`AppearanceHub`），旧路由
/// `Shezhi_*` 仍会跳转；这里直接用新版分组路由，少一次重定向。
const Map<String, UcenterSettingsSpec> ucenterSettingsSpecs = {
  'jiben': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=jiben',
    type: 'jiben_liulan',
    title: '优化浏览设置',
    description: '标题标红、分页方式、新标签页',
  ),
  'waiguan': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=waiguan',
    type: 'view_save',
    title: '主题外观设置',
    description: '主题配色、字号、列表密度与定时换主题',
  ),
  'daohang': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=daohang',
    type: 'jiben_daohang',
    title: '顶部导航设置',
    description: '电脑端 / 手机端顶部导航',
  ),
  'cebian': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=cebian',
    type: 'jiben_cebian',
    title: '侧边栏目设置',
    description: '首页、分类页、文章页与其它页面的侧边栏目',
  ),
  'moyu': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=moyu',
    type: 'jiben_moyu',
    title: '优化摸鱼设置',
    description: '伪装标题、图标与轮换',
  ),
  'css': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=css',
    type: 'jiben_css',
    title: '自定义 CSS 样式',
    description: '自定义 CSS 样式',
  ),
  'js': UcenterSettingsSpec(
    route: 'grp-Shezhi/AppearanceHub?pane=js',
    type: 'jiben_js',
    title: '自定义 JS 脚本',
    description: '自定义 JS 脚本',
  ),
  // 商品转链（同一套 shezhi_fun.php 表单，字段是各平台的密钥与格式）
  'zhuanlian_taobao': UcenterSettingsSpec(
    route: 'grp-Zhuanlian/ZhuanlianHub?pane=taobao',
    type: 'zhuanlian_taobao',
    title: '淘宝转链设置',
    description: 'AppKey / AppSecret / PID 与链接格式',
  ),
  'zhuanlian_jingdong': UcenterSettingsSpec(
    route: 'grp-Zhuanlian/ZhuanlianHub?pane=jd',
    type: 'zhuanlian_jingdong',
    title: '京东转链设置',
    description: '联盟 unionId / positionId 与链接格式',
  ),
  'zhuanlian_pinduoduo': UcenterSettingsSpec(
    route: 'grp-Zhuanlian/ZhuanlianHub?pane=pdd',
    type: 'zhuanlian_pinduoduo',
    title: '拼多多转链设置',
    description: 'AppKey / AppSecret / PID 与链接格式',
  ),
};

/// 基本设置入口。
const List<String> ucenterBasicSettingsKeys = [
  'jiben',
  'waiguan',
  'daohang',
  'cebian',
  'moyu',
  'css',
  'js',
];

/// 商品转链的三个平台。
const List<String> ucenterTransferKeys = [
  'zhuanlian_taobao',
  'zhuanlian_jingdong',
  'zhuanlian_pinduoduo',
];

/// 基本设置页：用内置 WebView 打开网站对应路由。
class SettingsFormPage extends StatelessWidget {
  final UcenterSettingsSpec spec;

  const SettingsFormPage({super.key, required this.spec});

  @override
  Widget build(BuildContext context) =>
      UcenterViewPage(route: spec.route, title: spec.title);
}
