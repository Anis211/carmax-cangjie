import { LengthMetrics } from '@kit.ArkUI';
import {
  Car, DiscountCardResult, LiveSession, LoyaltyTier, Overview, OverviewPriority, PartOrder, RepairWork, Visit
} from '../../core/Models';
import { carTitle, formatDate, formatMoney } from '../../core/Format';
import {
  BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, PANEL_RADIUS, PAGE_PADDING, TITLE_SIZE
} from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { StatusPill } from '../../components/StatusPill';

const MASCOT_SIZE = 72;
const STAT_MIN_WIDTH = 150;
const CAROUSEL_HEIGHT = 230;
const DONE_VISITS = ['completed', 'cancelled'];
const CHANNEL_LABELS: Record<string, string> = {
  'telegram': 'Telegram', 'whatsapp': 'WhatsApp', 'instagram': 'Instagram'
};

interface Stat {
  id: string;
  label: string;
  value: number;
}

@Component
export struct HomeTab {
  @Consume('nav') nav: NavPathStack;
  @Prop overview: Overview;
  @Prop card: DiscountCardResult | null = null;
  @Prop name: string = '';
  selectTab: (id: string) => void = () => {
  };
  addVehicle: () => void = () => {
  };
  focus: (carId: number | null) => void = () => {
  };

  activeVisits(visits: Visit[] = this.overview.visits): Visit[] {
    return visits.filter((visit: Visit) => !DONE_VISITS.includes(visit.status));
  }

  activeOrders(orders: PartOrder[] = this.overview.orders): PartOrder[] {
    return orders.filter((order: PartOrder) => order.active);
  }

  inFlight(): OverviewPriority {
    const priority = this.overview.priority;
    return {
      orders: this.activeOrders(priority === null ? this.overview.orders : priority.orders),
      visits: this.activeVisits(priority === null ? this.overview.visits : priority.visits),
      sessions: (priority === null ? this.overview.sessions : priority.sessions)
        .filter((session: LiveSession) => session.status === 'active')
    };
  }

  linkedChannels(): string[] {
    return this.overview.channels.filter((channel: string) => channel !== 'website')
      .map((channel: string) => CHANNEL_LABELS[channel] ?? channel);
  }

  pinned(): Car | null {
    return this.overview.garage.find((car: Car) => car.id === this.overview.pinned_car_id) ?? null;
  }

  stats(): Stat[] {
    let completedWorks = 0;
    this.overview.visits.forEach((visit: Visit) => {
      completedWorks += visit.works.filter((work: RepairWork) => work.status === 'completed').length;
    });
    return [
      { id: 'garage', label: 'Автомобили', value: this.overview.garage.length },
      { id: 'orders', label: 'Активные заказы', value: this.activeOrders().length },
      { id: 'visits', label: 'Активные записи', value: this.activeVisits().length },
      { id: 'works', label: 'Выполненные работы', value: completedWorks },
      { id: 'sessions', label: 'Ремонт онлайн',
        value: this.overview.sessions.filter((session: LiveSession) => session.status === 'active').length }
    ];
  }

  openStat(id: string): void {
    if (id === 'works' && this.overview.garage.length === 1) {
      this.nav.pushPath({ name: 'CarPage', param: this.overview.garage[0].id });
    } else {
      this.selectTab(id === 'works' ? 'garage' : id);
    }
  }

  @Builder
  slide(kicker: string, title: string, lines: string[], action: string, tab: string) {
    Card() {
      Text(kicker).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(title).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      ForEach(lines, (line: string) => {
        Text(line).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft')).maxLines(2)
      }, (line: string) => line)
      AppButton({ label: action, secondary: true, action: () => this.selectTab(tab) })
    }
  }

  @Builder
  priorityCarousel(live: OverviewPriority) {
    Swiper() {
      if (live.sessions.length > 0) {
        this.slide('Сейчас в сервисе', 'Ваш ремонт идёт в прямом эфире',
          ['Изменения от мастера появятся здесь сразу после сохранения.'], 'Открыть сеанс', 'sessions')
      }
      if (live.visits.length > 0) {
        this.slide('Запись на ремонт', 'Ваш визит уже запланирован', live.visits.map((visit: Visit) =>
          `${formatDate(visit.date)} · ${visit.start_time ?? 'время уточняется'} · ${carTitle(visit.client_car_make,
            visit.client_car_model, 'Автомобиль')}`), 'Подробнее', 'visits')
      }
      if (live.orders.length > 0) {
        this.slide('Заказы запчастей', 'Запчасти в пути', live.orders.map((order: PartOrder) =>
          `№${order.order_id} · ${order.items.length} поз. · ${formatMoney(order.total)}`), 'Открыть заказы',
          'orders')
      }
    }
    .height(CAROUSEL_HEIGHT)
    .loop(false)
    .itemSpace(GAP)
    .indicator(new DotIndicator().selectedColor($r('app.color.accent')))
  }

  @Builder
  welcomeHero() {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 6 }) {
          Text('С возвращением,').fontSize(HEADING_SIZE).fontColor($r('app.color.copy'))
          Text(`${this.name}.`).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Image($r('app.media.maxibot')).width(MASCOT_SIZE).height(MASCOT_SIZE)
      }
      Text('Подбирайте подходящие запчасти, храните данные автомобилей и следите за историей обслуживания ' +
        'Carmax в одном месте.').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: 'Найти запчасти', action: () => this.nav.pushPath({ name: 'Catalog' }) })
      AppButton({ label: 'Мои автомобили', secondary: true, action: () => this.selectTab('garage') })
    }
  }

  scopeHint(): string {
    const car = this.pinned();
    if (this.overview.garage.length === 1) {
      return car === null ? 'Закрепите автомобиль, чтобы все разделы показывали данные только по нему.' :
        'Все разделы показывают данные только по этому автомобилю.';
    }
    return car === null ? 'Автомобиль не выбран. Сначала показаны самые новые события по всему гаражу.' :
      `Показаны данные для ${car.make} ${car.model}.`;
  }

  @Builder
  pinButton(car: Car) {
    Button({ type: ButtonType.Capsule }) {
      Text(car.id === this.overview.pinned_car_id ? 'Показать все' : 'Закрепить').fontSize(CAPTION_SIZE)
        .fontColor(car.id === this.overview.pinned_car_id ? $r('app.color.accent_text') : $r('app.color.copy'))
    }
    .padding({ left: 12, right: 12 })
    .backgroundColor(car.id === this.overview.pinned_car_id ? $r('app.color.accent_wash') : $r('app.color.panel'))
    .border({ width: 1, color: $r('app.color.line') })
    .accessibilityText(car.id === this.overview.pinned_car_id ? 'Показать все автомобили' :
      `Выбрать ${car.make} ${car.model}`)
    .onClick(() => this.focus(car.id === this.overview.pinned_car_id ? null : car.id))
  }

  @Builder
  garagePanel() {
    Card() {
      Text('Ваш гараж').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      if (this.overview.garage.length === 0) {
        Text('Какой у вас автомобиль?').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.copy'))
        Text('Сохраните автомобиль один раз — дальше запчасти, заказы и история ремонта подбираются по нему.')
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        AppButton({ label: 'Добавить в гараж', action: this.addVehicle })
      } else {
        Text(this.scopeHint()).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      }
      ForEach(this.overview.garage, (car: Car) => {
        Row({ space: GAP }) {
          Column({ space: 2 }) {
            Text(`${car.make} ${car.model}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.copy'))
            Text(`${car.year} · VIN ${car.vin}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            Text('История ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .onClick(() => this.nav.pushPath({ name: 'CarPage', param: car.id }))
          this.pinButton(car)
        }
        .width('100%')
      }, (car: Car) => `${car.id}`)
    }
  }

  @Builder
  statCards() {
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(GAP), cross: LengthMetrics.vp(GAP) } }) {
      ForEach(this.stats(), (stat: Stat) => {
        Column({ space: 4 }) {
          Text(stat.label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          Text(`${stat.value}`).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        }
        .alignItems(HorizontalAlign.Start)
        .constraintSize({ minWidth: STAT_MIN_WIDTH })
        .flexGrow(1)
        .padding(PAGE_PADDING)
        .borderRadius(PANEL_RADIUS)
        .backgroundColor($r('app.color.panel'))
        .border({ width: 1, color: $r('app.color.line') })
        .accessibilityText(`${stat.label}: ${stat.value}`)
        .onClick(() => this.openStat(stat.id))
      }, (stat: Stat) => stat.id)
    }
  }

  @Builder
  discountCard(result: DiscountCardResult) {
    Card() {
      Row() {
        Text('Скидочная карта').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text')).layoutWeight(1)
        StatusPill({ status: result.card.has_card ? 'completed' : 'pending',
          label: result.card.has_card ? 'Карта активна' : 'Карта не выпущена' })
      }
      .width('100%')
      Row({ space: GAP }) {
        Text(`${result.card.percent}%`).fontSize(TITLE_SIZE * 1.5).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.accent_text'))
        Column() {
          Text(result.card.has_card ? result.card.name : 'Старт').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy'))
          Text('на запчасти и работы').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        .alignItems(HorizontalAlign.Start)
      }
      Row({ space: 4 }) {
        ForEach(result.tiers, (tier: LoyaltyTier) => {
          Column({ space: 4 }) {
            Progress({ value: tier.level <= result.card.level ? 1 : 0, total: 1, type: ProgressType.Linear })
              .color($r('app.color.accent'))
            Text(`${tier.percent}%`).fontSize(CAPTION_SIZE)
              .fontColor(tier.level === result.card.level ? $r('app.color.accent_text') : $r('app.color.muted'))
          }
          .layoutWeight(1)
          .accessibilityText(`${tier.name}, ${tier.percent}%`)
        }, (tier: LoyaltyTier) => tier.key)
      }
      Text(result.card.next_step).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      Text(`Покупок: ${result.standing.purchases} · Визитов: ${result.standing.visits} · ` +
        `Потрачено: ${formatMoney(result.standing.spent)}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    }
  }

  build() {
    Column({ space: GAP }) {
      if (this.inFlight().sessions.length + this.inFlight().visits.length + this.inFlight().orders.length > 0) {
        this.priorityCarousel(this.inFlight())
      } else {
        this.welcomeHero()
      }
      if (this.linkedChannels().length > 0) {
        Card() {
          Text(`Подключена история: ${this.linkedChannels().join(' и ')}`).fontSize(BODY_SIZE)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          Text('Мы сопоставили её с подтверждённым номером телефона, поэтому заказы, визиты и ремонты также ' +
            'отображаются здесь.').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
      }
      this.garagePanel()
      this.statCards()
      if (this.card !== null) {
        this.discountCard(this.card)
      }
    }
  }
}
