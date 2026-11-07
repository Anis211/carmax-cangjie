import { BODY_SIZE, CAPTION_SIZE } from '../core/Theme';

@Builder
export function fact(label: string, value: string) {
  Row() {
    Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).layoutWeight(1)
    Text(value).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
  }
  .width('100%')
}
