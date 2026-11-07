import { statusLabel, statusTone } from '../core/Format';
import { CAPTION_SIZE } from '../core/Theme';

const PILL_RADIUS = 999;

export function toneText(tone: string): Resource {
  if (tone === 'success') {
    return $r('app.color.success_text');
  }
  if (tone === 'info') {
    return $r('app.color.info_text');
  }
  return tone === 'danger' ? $r('app.color.danger_text') : $r('app.color.warning_text');
}

function toneWash(tone: string): Resource {
  if (tone === 'success') {
    return $r('app.color.success_wash');
  }
  if (tone === 'info') {
    return $r('app.color.info_wash');
  }
  return tone === 'danger' ? $r('app.color.danger_wash') : $r('app.color.warning_wash');
}

@Component
export struct StatusPill {
  @Prop status: string = '';
  @Prop label: string = '';

  build() {
    Text(this.label === '' ? statusLabel(this.status) : this.label)
      .fontSize(CAPTION_SIZE)
      .fontColor(toneText(statusTone(this.status)))
      .backgroundColor(toneWash(statusTone(this.status)))
      .borderRadius(PILL_RADIUS)
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
  }
}
