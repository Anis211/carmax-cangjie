import { t } from '../../core/I18n';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_RADIUS } from '../../core/Theme';

export const NO_CAR_KEY = 'none';
const ICON_SIZE = 20;
const MENU_WIDTH = 300;
const ROW_PADDING = 12;

export interface CarOption {
  key: string;
  title: string;
  year: string;
  sub: string;
  vin: boolean;
  tone: string;
}

const NO_CAR: CarOption = {
  key: NO_CAR_KEY, title: t('Без выбора автомобиля'), year: '', sub: t('Поиск без привязки к VIN'), vin: false, tone: ''
};

function subColor(option: CarOption): ResourceColor {
  if (option.tone === 'reference') {
    return $r('app.color.warning_text');
  }
  return option.vin ? $r('app.color.copy_soft') : $r('app.color.muted');
}

@Component
export struct MaxibotCarChooser {
  @Prop cars: CarOption[] = [];
  @Prop value: string = NO_CAR_KEY;
  onChange: (key: string) => void = () => {};

  options(): CarOption[] {
    return [NO_CAR].concat(this.cars);
  }

  selected(): CarOption {
    return this.options().find((option: CarOption) => option.key === this.value) ?? NO_CAR;
  }

  @Builder
  menu() {
    Column() {
      ForEach(this.options(), (option: CarOption) => {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(option.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
              if (option.year !== '') {
                Text(option.year).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              }
            }
            Text(option.sub)
              .fontSize(CAPTION_SIZE)
              .fontColor(subColor(option))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          if (option.key === this.value) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(ICON_SIZE).fontColor([$r('app.color.accent_text')])
          }
        }
        .width('100%')
        .padding(ROW_PADDING)
        .accessibilityText(`${option.title}, ${option.sub}`)
        .accessibilitySelected(option.key === this.value)
        .onClick(() => {
          if (option.key !== this.value) {
            this.onChange(option.key);
          }
        })
      }, (option: CarOption) => option.key)
    }
    .width(MENU_WIDTH)
  }

  build() {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.car')).fontSize(ICON_SIZE).fontColor([$r('app.color.accent_text')])
      Column({ space: 2 }) {
        Text(this.selected().title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.selected().key !== NO_CAR_KEY) {
          Text(this.selected().sub)
            .fontSize(CAPTION_SIZE)
            .fontColor(subColor(this.selected()))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(ICON_SIZE - 4).fontColor([$r('app.color.muted')])
    }
    .width('100%')
    .padding({ left: ROW_PADDING, right: ROW_PADDING, top: 8, bottom: 8 })
    .borderRadius(CONTROL_RADIUS)
    .backgroundColor($r('app.color.panel'))
    .accessibilityText(t('Автомобиль для поиска запчастей: {0}, {1}', this.selected().title, this.selected().sub))
    .bindMenu(this.menu())
  }
}
