import { GAP, PANEL_RADIUS } from '../core/Theme';
import { t } from '../core/I18n';

const PULSE_MS = 900;
const DIM_OPACITY = 0.45;

@Component
export struct Skeleton {
  @Prop blocks: number[] = [];
  @State dim: boolean = false;

  build() {
    Column({ space: GAP }) {
      ForEach(this.blocks, (height: number) => {
        Column().width('100%').height(height).borderRadius(PANEL_RADIUS).backgroundColor($r('app.color.panel_soft'))
      }, (height: number, index: number) => `${index}:${height}`)
    }
    .width('100%')
    .opacity(this.dim ? DIM_OPACITY : 1)
    .animation({ duration: PULSE_MS, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut })
    .onAppear(() => this.dim = true)
    .accessibilityText(t('Загрузка'))
  }
}
