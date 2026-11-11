import { formatMoney } from '../core/Format';
import { CAPTION_SIZE } from '../core/Theme';

@Component
export struct DiscountLine {
  @Prop listTotal: number = 0;
  @Prop label: string = '';
  @Prop saved: number = 0;

  build() {
    Row({ space: 6 }) {
      Text(formatMoney(this.listTotal)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        .decoration({ type: TextDecorationType.LineThrough })
      Text(`${this.label}: −${formatMoney(this.saved)}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
    }
  }
}
