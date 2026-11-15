import { GAP, PAGE_PADDING, PANEL_RADIUS } from '../core/Theme';

const REVEAL_MS = 320;
const REVEAL_SHIFT = 14;
const REVEAL_RATIO = 0.1;
const GLOW_MS = 1400;
const GLOW_RADIUS = 18;

@Component
export struct Card {
  @BuilderParam content: () => void;
  @Prop live: boolean = false;
  @State seen: boolean = false;
  @State glow: boolean = false;

  build() {
    Column({ space: GAP }) {
      this.content()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
    .borderRadius(PANEL_RADIUS)
    .backgroundColor($r('app.color.panel'))
    .border({ width: this.live ? 2 : 1, color: this.live ? $r('app.color.accent') : $r('app.color.line') })
    .shadow({ radius: this.live && this.glow ? GLOW_RADIUS : 0, color: $r('app.color.accent_wash') })
    .animation({ duration: GLOW_MS, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut })
    .opacity(this.seen ? 1 : 0)
    .translate({ y: this.seen ? 0 : REVEAL_SHIFT })
    .animation({ duration: REVEAL_MS, curve: Curve.EaseOut })
    .onVisibleAreaChange([REVEAL_RATIO], (visible: boolean) => {
      if (visible) {
        this.seen = true;
        this.glow = this.live;
      }
    })
  }
}
