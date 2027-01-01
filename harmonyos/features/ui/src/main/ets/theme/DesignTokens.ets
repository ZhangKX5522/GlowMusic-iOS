import { curves } from '@kit.ArkUI';

/**
 * Lumia HarmonyOS 设计令牌与物理弹簧曲线（1:1 对齐 iOS Lumia v4.5.0 视觉规范）
 */
export class LumiaTokens {
  // 语义色资源（自动响应 HarmonyOS 浅色 / 深色模式）
  static readonly ACCENT: Resource = $r('app.color.lumia_accent');
  static readonly PAGE_BG: Resource = $r('app.color.lumia_page_bg');
  static readonly CARD_BG: Resource = $r('app.color.lumia_card_bg');
  static readonly GROUPED_ROW_BG: Resource = $r('app.color.lumia_grouped_row_bg');
  static readonly DIVIDER: Resource = $r('app.color.lumia_divider');
  static readonly TEXT_PRIMARY: Resource = $r('app.color.lumia_text_primary');
  static readonly TEXT_SECONDARY: Resource = $r('app.color.lumia_text_secondary');
  static readonly TEXT_TERTIARY: Resource = $r('app.color.lumia_text_tertiary');
  static readonly CHIP_BG: Resource = $r('app.color.lumia_chip_bg');
  static readonly CHIP_BORDER: Resource = $r('app.color.lumia_chip_border');
  static readonly MINI_BAR_BG: Resource = $r('app.color.lumia_mini_bar_bg');
  static readonly ROW_BTN_BG: Resource = $r('app.color.lumia_row_btn_bg');

  // 品牌与平台固定色
  static readonly ACCENT_HEX: string = '#FA2E47';
  static readonly NETEASE_HEX: string = '#E60026';
  static readonly BILIBILI_HEX: string = '#FB7299';
  static readonly QQ_HEX: string = '#12B76A';
  static readonly KUGOU_HEX: string = '#2589FF';

  // 沉浸式全屏播放页固定深色态色阶
  static readonly PLAYER_TEXT_PRIMARY: string = '#FFFFFFFF';
  static readonly PLAYER_TEXT_SECONDARY: string = '#B8FFFFFF';
  static readonly PLAYER_TEXT_MUTED: string = '#66FFFFFF';
  static readonly PLAYER_GLASS_BG: string = '#22FFFFFF';
  static readonly PLAYER_GLASS_BORDER: string = '#2EFFFFFF';

  // 字号层级
  static readonly TITLE_LARGE: number = 34;
  static readonly TITLE_SECTION: number = 20;
  static readonly ROW_TITLE: number = 16;
  static readonly ROW_SUBTITLE: number = 13;
  static readonly CAPTION: number = 12;

  // 圆角与间距
  static readonly RADIUS_CARD: number = 16;
  static readonly RADIUS_ARTWORK_SM: number = 8;
  static readonly RADIUS_ARTWORK_MD: number = 12;
  static readonly RADIUS_ARTWORK_LG: number = 18;
  static readonly PAGE_H_PADDING: number = 16;
  static readonly BOTTOM_CLEARANCE: number = 148;

  // 1:1 复刻 Apple Music / Lumia iOS 双弹簧曲线
  static springA(): ICurve {
    return curves.interpolatingSpring(0, 1.0, 300.0, 40.0);
  }

  static springB(): ICurve {
    return curves.interpolatingSpring(0, 1.0, 986.0, 62.0);
  }

  static springCoverScale(): ICurve {
    return curves.interpolatingSpring(0, 1.0, 220.0, 26.0);
  }
}
