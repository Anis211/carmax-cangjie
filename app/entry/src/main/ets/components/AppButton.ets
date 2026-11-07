import { CONTROL_HEIGHT, CONTROL_RADIUS, BODY_SIZE } from '../core/Theme';

const SPINNER_SIZE = 18;
const DISABLED_OPACITY = 0.45;

@Component
export struct AppButton {
  @Prop label: string = '';
  @Prop loading: boolean = false;
  @Prop ready: boolean = true;
  secondary: boolean = false;
  action: () => void = () => {
  };

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        if (this.loading) {
          LoadingProgress()
            .width(SPINNER_SIZE)
            .height(SPINNER_SIZE)
            .color(this.secondary ? $r('app.color.copy') : $r('app.color.on_accent'))
        }
        Text(this.label)
          .fontSize(BODY_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.secondary ? $r('app.color.copy') : $r('app.color.on_accent'))
      }
    }
    .width('100%')
    .height(CONTROL_HEIGHT)
    .borderRadius(CONTROL_RADIUS)
    .backgroundColor(this.secondary ? Color.Transparent : $r('app.color.accent'))
    .border(this.secondary ? { width: 1, color: $r('app.color.line') } : { width: 0 })
    .enabled(this.ready && !this.loading)
    .opacity(this.ready || this.loading ? 1 : DISABLED_OPACITY)
    .onClick(() => this.action())
  }
}
