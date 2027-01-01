import {
  HapticsManager,
  ManualGlowLineChoice,
  ManualGlowMark,
  ManualGlowResolver,
  PlayerStore
} from 'lumia_core';
import { LumiaTokens } from '../theme/DesignTokens';
import { LumiaSymbols } from '../theme/SymbolMap';

/**
 * 手动长音发光编辑器（1:1 兼容 iOS/Windows `text:` 归一化键格式）：
 * 支持为任意歌词行添加整行或指定短语手动发光标记，实时同步至 120Hz 舞台。
 */
@ComponentV2
export struct ManualGlowEditorSheet {
  @Param @Require store: PlayerStore;
  @Event onClose: () => void = () => {};

  @Local selectedLineKey: string = '';
  @Local phraseInput: string = '';

  private lineChoices(): ManualGlowLineChoice[] {
    return ManualGlowResolver.orderedLineChoices(this.store.parsedLyrics);
  }

  private activeMarks(): ManualGlowMark[] {
    const _rev = this.store.manualGlowRevision;
    if (_rev < 0) { return []; }
    return this.store.currentTrackManualGlows();
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('手动长音特效')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(LumiaTokens.TEXT_PRIMARY)
          .layoutWeight(1)

        if (this.activeMarks().length > 0) {
          Button({ type: ButtonType.Capsule }) {
            Text('清空')
              .fontSize(13)
              .fontColor(LumiaTokens.ACCENT)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          }
          .backgroundColor(LumiaTokens.CHIP_BG)
          .onClick(() => {
            HapticsManager.tap();
            this.store.clearManualGlowMarks();
          })
        }

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(LumiaSymbols.XMARK)
            .fontSize(16)
            .fontColor([LumiaTokens.TEXT_SECONDARY])
        }
        .width(34)
        .height(34)
        .backgroundColor(LumiaTokens.CHIP_BG)
        .onClick(() => {
          this.onClose();
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 16, bottom: 12 })

      // 已添加规则
      if (this.activeMarks().length > 0) {
        Column({ space: 8 }) {
          Text(`已生效规则 (${this.activeMarks().length})`)
            .fontSize(13)
            .fontWeight(600)
            .fontColor(LumiaTokens.TEXT_SECONDARY)
            .width('100%')

          ForEach(
            this.activeMarks(),
            (mark: ManualGlowMark) => {
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text(mark.displayLineText)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(LumiaTokens.TEXT_PRIMARY)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(mark.phrase.length > 0 ? `指定短语：${mark.phrase}` : '整行长音发光')
                    .fontSize(12)
                    .fontColor(LumiaTokens.ACCENT)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph(LumiaSymbols.TRASH)
                    .fontSize(15)
                    .fontColor([LumiaTokens.TEXT_SECONDARY])
                }
                .width(32)
                .height(32)
                .backgroundColor(LumiaTokens.CHIP_BG)
                .onClick(() => {
                  HapticsManager.tap();
                  this.store.removeManualGlowMark(mark.id);
                })
              }
              .width('100%')
              .padding(12)
              .borderRadius(12)
              .backgroundColor(LumiaTokens.CARD_BG)
            },
            (mark: ManualGlowMark) => mark.id
          )
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 12 })
      }

      // 选定行 + 短语输入
      if (this.selectedLineKey.length > 0) {
        Row({ space: 8 }) {
          TextInput({ placeholder: '留空则整行发光，或输入词句', text: this.phraseInput })
            .layoutWeight(1)
            .height(40)
            .borderRadius(10)
            .backgroundColor(LumiaTokens.CARD_BG)
            .fontColor(LumiaTokens.TEXT_PRIMARY)
            .placeholderColor(LumiaTokens.TEXT_TERTIARY)
            .onChange((val: string) => {
              this.phraseInput = val;
            })

          Button({ type: ButtonType.Capsule }) {
            Text('添加')
              .fontSize(14)
              .fontWeight(600)
              .fontColor('#FFFFFFFF')
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          }
          .backgroundColor(LumiaTokens.ACCENT)
          .onClick(() => {
            HapticsManager.success();
            this.store.addManualGlowMark(this.selectedLineKey, this.phraseInput);
            this.phraseInput = '';
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 12 })
      }

      // 歌词行列表
      List({ space: 6 }) {
        ForEach(
          this.lineChoices(),
          (choice: ManualGlowLineChoice) => {
            ListItem() {
              Row({ space: 10 }) {
                Text(choice.text)
                  .fontSize(15)
                  .fontColor(
                    this.selectedLineKey === choice.key
                      ? LumiaTokens.ACCENT
                      : LumiaTokens.TEXT_PRIMARY
                  )
                  .fontWeight(this.selectedLineKey === choice.key ? 600 : FontWeight.Normal)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)

                if (choice.occurrences.length > 1) {
                  Text(`×${choice.occurrences.length}`)
                    .fontSize(12)
                    .fontColor(LumiaTokens.TEXT_TERTIARY)
                    .fontFeature('"tnum" 1')
                }
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 11, bottom: 11 })
              .borderRadius(12)
              .backgroundColor(
                this.selectedLineKey === choice.key ? LumiaTokens.CHIP_BG : LumiaTokens.CARD_BG
              )
              .onClick(() => {
                HapticsManager.selection();
                this.selectedLineKey = choice.key;
              })
            }
          },
          (choice: ManualGlowLineChoice) => choice.key
        )
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LumiaTokens.PAGE_BG)
  }
}
