import { t } from '../core/I18n';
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
  { title: t('Запрос'), text: t('Опишите, что случилось или какая деталь нужна, на сайте или в Telegram.') },
  { title: t('Автомобиль'), text: t('Подбор идёт по VIN или данным машины, поэтому совместимость проверяется сразу.') },
  { title: t('Поиск'), text: t('Наличие и цены берутся из каталогов поставщиков в момент запроса.') },
  { title: t('Заказ или запись'), text: t('Вы оформляете заказ запчастей или записываетесь на ремонт. Решаете вы.') },
  { title: t('Выдача'), text: t('Сервис согласует с вами детали, ведёт ремонт и сообщает, когда машина готова.') }
];

const PATHS: Path[] = [
  {
    kicker: t('Запчасти'), title: t('Нужна деталь'), cta: t('Открыть каталог'), target: 'Catalog',
    points: [t('Совместимость по VIN, а не по фотографии'), t('Варианты от разных поставщиков рядом'),
      t('Заказ и его статус в личном кабинете')]
  },
  {
    kicker: t('Ремонт'), title: t('Нужен сервис'), cta: t('Войти и записаться'), target: 'SignIn',
    points: [t('Запись в сервис из кабинета или чата'), t('Запчасти согласуются с вами до установки'),
      t('Ход ремонта онлайн и в Telegram')]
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
      Text(t('Carmax · Астана')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(t('Подбор запчастей и ремонт — в одном месте.'))
        .fontSize(TITLE_SIZE)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      Text(t('Опишите задачу Maxibot. Он определит автомобиль, найдёт подходящие запчасти у поставщиков и поможет оформить заказ или записаться в сервис.'))
        .fontSize(BODY_SIZE)
        .fontColor($r('app.color.muted'))
      Row({ space: GAP }) {
        Text(t('Чем\nпомочь?'))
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
      AppButton({ label: t('Войти или создать аккаунт'), action: () => this.nav.pushPath({ name: 'SignIn' }) })
      AppButton({ label: t('Каталог запчастей'), secondary: true, action: () => this.nav.pushPath({ name: 'Catalog' }) })
      AppButton({ label: t('Личный кабинет'), secondary: true, action: () => AppStorage.setOrCreate('home', 'Guest') })
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  stages() {
    Card() {
      Text(t('Как это работает')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(t('Один путь от вопроса до выдачи')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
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
          Button(t('Настройки сервера'), { type: ButtonType.Normal })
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
