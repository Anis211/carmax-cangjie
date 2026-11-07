import { AppButton } from './AppButton';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../core/Theme';

@Component
export struct EmptyState {
  title: string = '';
  text: string = '';
  actionLabel: string = '';
  action: () => void = () => {
  };

  build() {
    Column({ space: GAP }) {
      Text(this.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text(this.text).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
      if (this.actionLabel !== '') {
        AppButton({ label: this.actionLabel, secondary: true, action: this.action })
      }
    }
    .width('100%')
    .padding(PAGE_PADDING)
  }
}
