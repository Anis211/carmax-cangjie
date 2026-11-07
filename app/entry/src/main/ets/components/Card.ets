import { GAP, PAGE_PADDING, PANEL_RADIUS } from '../core/Theme';

@Component
export struct Card {
  @BuilderParam content: () => void;

  build() {
    Column({ space: GAP }) {
      this.content()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
    .borderRadius(PANEL_RADIUS)
    .backgroundColor($r('app.color.panel'))
    .border({ width: 1, color: $r('app.color.line') })
  }
}
