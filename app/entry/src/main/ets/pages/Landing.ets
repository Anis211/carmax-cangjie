import { AppButton } from '../components/AppButton';
import { Card } from '../components/Card';
import {
  BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, GAP, HEADING_SIZE, KICKER_SIZE, PAGE_PADDING, TITLE_SIZE
} from '../core/Theme';

const MASCOT_SIZE = 120;
const FLOAT_OFFSET = -9;
const FLOAT_MS = 2700;
const ENTER_MS = 460;
const STAGGER_MS = 80;

interface Stage {
  title: string;
  text: string;
}

interface Path {
  kicker: string;
  title: string;
  points: string[];
  cta: string;
  target: string;
}

const STAGES: Stage[] = [
  { title: 'Запрос', text: 'Опишите, что случилось или какая деталь нужна, на сайте или в Telegram.' },
  { title: 'Автомобиль', text: 'Подбор идёт по VIN или данным машины, поэтому совместимость проверяется сразу.' },
  { title: 'Поиск', text: 'Наличие и цены берутся из каталогов поставщиков в момент запроса.' },
  { title: 'Заказ или запись', text: 'Вы оформляете заказ запчастей или записываетесь на ремонт. Решаете вы.' },
  { title: 'Выдача', text: 'Сервис согласует с вами детали, ведёт ремонт и сообщает, когда машина готова.' }
];

const PATHS: Path[] = [
  {
    kicker: 'Запчасти', title: 'Нужна деталь', cta: 'Открыть каталог', target: 'Catalog',
    points: ['Совместимость по VIN, а не по фотографии', 'Варианты от разных поставщиков рядом',
      'Заказ и его статус в личном кабинете']
  },
  {
    kicker: 'Ремонт', title: 'Нужен сервис', cta: 'Войти и записаться', target: 'SignIn',
    points: ['Запись в сервис из кабинета или чата', 'Запчасти согласуются с вами до установки',
      'Ход ремонта онлайн и в Telegram']
  }
];

@Component
export struct Landing {
  @Consume('nav') nav: NavPathStack;
  @State shown: boolean = false;
  @State float: number = 0;

  aboutToAppear(): void {
    this.shown = true;
    setTimeout(() => this.float = FLOAT_OFFSET, ENTER_MS);
  }

  enter(index: number): TransitionEffect {
    return TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 24 }))
      .animation({ duration: ENTER_MS, curve: Curve.EaseOut, delay: index * STAGGER_MS });
  }

  @Builder
  hero() {
    Column({ space: GAP }) {
      Text('Carmax · Астана').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text('Подбор запчастей и ремонт — в одном месте.')
        .fontSize(TITLE_SIZE)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      Text('Опишите задачу Maxibot. Он определит автомобиль, найдёт подходящие запчасти у поставщиков и поможет ' +
        'оформить заказ или записаться в сервис.')
        .fontSize(BODY_SIZE)
        .fontColor($r('app.color.muted'))
      Row({ space: GAP }) {
        Text('Чем\nпомочь?')
          .fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.copy'))
          .padding(10)
          .borderRadius(12)
          .backgroundColor($r('app.color.panel_soft'))
        Image($r('app.media.maxibot'))
          .width(MASCOT_SIZE)
          .height(MASCOT_SIZE)
          .translate({ y: this.float })
          .animation({ duration: FLOAT_MS, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut })
          .accessibilityText('Maxibot')
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      AppButton({ label: 'Войти или создать аккаунт', action: () => this.nav.pushPath({ name: 'SignIn' }) })
      AppButton({ label: 'Каталог запчастей', secondary: true, action: () => this.nav.pushPath({ name: 'Catalog' }) })
      AppButton({ label: 'Личный кабинет', secondary: true, action: () => AppStorage.setOrCreate('home', 'Guest') })
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  stages() {
    Card() {
      Text('Как это работает').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text('Один путь от вопроса до выдачи').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      ForEach(STAGES, (stage: Stage, index: number) => {
        Row({ space: GAP }) {
          Text(`${index + 1}`)
            .width(28)
            .height(28)
            .borderRadius(14)
            .textAlign(TextAlign.Center)
            .fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.on_accent'))
            .backgroundColor($r('app.color.accent'))
          Column({ space: 2 }) {
            Text(stage.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
            Text(stage.text).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .alignItems(VerticalAlign.Top)
      }, (stage: Stage) => stage.title)
    }
  }

  @Builder
  path(path: Path) {
    Card() {
      Text(path.kicker).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(path.title).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      ForEach(path.points, (point: string) => {
        Text(`• ${point}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      }, (point: string) => point)
      AppButton({ label: path.cta, secondary: true, action: () => this.nav.pushPath({ name: path.target }) })
    }
  }

  build() {
    Scroll() {
      Column({ space: GAP * 2 }) {
        if (this.shown) {
          Column() {
            this.hero()
          }.transition(this.enter(0))
          Column() {
            this.stages()
          }.transition(this.enter(1))
          ForEach(PATHS, (path: Path, index: number) => {
            Column() {
              this.path(path)
            }.transition(this.enter(index + 2))
          }, (path: Path) => path.title)
          Button('Настройки сервера', { type: ButtonType.Normal })
            .backgroundColor(Color.Transparent)
            .fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.muted'))
            .height(CONTROL_HEIGHT)
            .onClick(() => this.nav.pushPath({ name: 'ServerSettings' }))
        }
      }
      .padding(PAGE_PADDING)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .backgroundColor($r('app.color.ground'))
  }
}
