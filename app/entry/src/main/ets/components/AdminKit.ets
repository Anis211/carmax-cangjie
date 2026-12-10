import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, KICKER_SIZE, PANEL_RADIUS } from '../core/Theme';

const CHIP_RADIUS = 999;
const CHIP_PADDING = 12;

export interface ChipOption {
  id: string;
  label: string;
}

@Component
export struct ChipRow {
  @Prop options: ChipOption[] = [];
  @Prop selected: string = '';
  onSelect: (id: string) => void = (_: string) => {};

  build() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.options, (option: ChipOption) => {
          Text(option.label)
            .fontSize(CAPTION_SIZE)
            .fontColor(option.id === this.selected ? $r('app.color.on_accent') : $r('app.color.copy'))
            .backgroundColor(option.id === this.selected ? $r('app.color.accent') : $r('app.color.panel_soft'))
            .borderRadius(CHIP_RADIUS)
            .padding({ left: CHIP_PADDING, right: CHIP_PADDING, top: 6, bottom: 6 })
            .onClick(() => this.onSelect(option.id))
        }, (option: ChipOption) => option.id)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }
}

@Component
export struct SearchField {
  @Prop placeholder: string = '';
  @State text: string = '';
  onSearch: (text: string) => void = (_: string) => {};

  build() {
    Search({ value: this.text, placeholder: this.placeholder })
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .onChange((value: string) => {
        this.text = value;
      })
      .onSubmit((value: string) => this.onSearch(value.trim()))
  }
}

@Builder
export function metric(value: string, caption: string) {
  Column({ space: 2 }) {
    Text(value).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
    Text(caption).fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
  }
  .alignItems(HorizontalAlign.Start)
  .padding(GAP)
  .borderRadius(PANEL_RADIUS)
  .backgroundColor($r('app.color.panel'))
  .layoutWeight(1)
}

@Builder
export function sectionTitle(text: string) {
  Text(text).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
}

@Builder
export function caption(text: string) {
  Text(text).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
}

@Builder
export function errorLine(text: string) {
  if (text !== '') {
    Text(text).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
  }
}

@Builder
export function body(text: string) {
  Text(text).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
}
