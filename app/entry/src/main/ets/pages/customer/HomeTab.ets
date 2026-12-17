import { t } from '../../core/I18n';
import {
  DiscountCardResult, LiveSession, LoyaltyTier, Overview, OverviewPriority, PartOrder, Visit
} from '../../core/Models';
import { carTitle, formatDate, formatMoney } from '../../core/Format';
import {
  BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, TITLE_SIZE
} from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { StatusPill } from '../../components/StatusPill';
import { HomeShowcase } from '../../components/HomeShowcase';
import { HomeBenefits } from '../../components/HomeBenefits';

const MASCOT_SIZE = 72;
const CAROUSEL_HEIGHT = 230;
const DONE_VISITS = ['completed', 'cancelled'];
const CHANNEL_LABELS: Record<string, string> = {
  'telegram': 'Telegram', 'whatsapp': 'WhatsApp', 'instagram': 'Instagram'
};

@Component
export struct HomeTab {
  @Consume('nav') nav: NavPathStack;
  @Prop overview: Overview;
  @Prop card: DiscountCardResult | null = null;
  @Prop name: string = '';
  selectTab: (id: string) => void = () => {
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
        this.slide(t('Сейчас в сервисе'), t('Ваш ремонт идёт в прямом эфире'),
          [t('Изменения от мастера появятся здесь сразу после сохранения.')], t('Открыть сеанс'), 'sessions')
      }
      if (live.visits.length > 0) {
        this.slide(t('Запись на ремонт'), t('Ваш визит уже запланирован'), live.visits.map((visit: Visit) =>
          `${formatDate(visit.date)} · ${visit.start_time ?? t('время уточняется')} · ${carTitle(visit.client_car_make,
            visit.client_car_model, t('Автомобиль'))}`), t('Подробнее'), 'visits')
      }
      if (live.orders.length > 0) {
        this.slide(t('Заказы запчастей'), t('Запчасти в пути'), live.orders.map((order: PartOrder) =>
          t('№{0} · {1} поз. · {2}', order.order_id, order.items.length, formatMoney(order.total))), t('Открыть заказы'),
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
          Text(t('С возвращением,')).fontSize(HEADING_SIZE).fontColor($r('app.color.copy'))
          Text(`${this.name}.`).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Image($r('app.media.maxibot')).width(MASCOT_SIZE).height(MASCOT_SIZE)
      }
      Text(t('Подбирайте подходящие запчасти, храните данные автомобилей и следите за историей обслуживания Carmax в одном месте.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: t('Найти запчасти'), action: () => this.nav.pushPath({ name: 'Catalog' }) })
      AppButton({ label: t('Мои автомобили'), secondary: true, action: () => this.selectTab('garage') })
    }
  }

  @Builder
  discountCard(result: DiscountCardResult) {
    Card() {
      Row() {
        Text(t('Скидочная карта')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text')).layoutWeight(1)
        StatusPill({ status: result.card.has_card ? 'completed' : 'pending',
          label: result.card.has_card ? t('Карта активна') : t('Карта не выпущена') })
      }
      .width('100%')
      Row({ space: GAP }) {
        Text(`${result.card.percent}%`).fontSize(TITLE_SIZE * 1.5).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.accent_text'))
        Column() {
          Text(result.card.has_card ? result.card.name : t('Старт')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy'))
          Text(t('на запчасти и работы')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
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
      Text(t('Покупок: {0} · Визитов: {1} · ', result.standing.purchases, result.standing.visits) +
        t('Потрачено: {0}', formatMoney(result.standing.spent))).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    }
  }

  build() {
    Column({ space: GAP }) {
      HomeShowcase({ selectTab: this.selectTab })
      if (this.inFlight().sessions.length + this.inFlight().visits.length + this.inFlight().orders.length > 0) {
        this.priorityCarousel(this.inFlight())
      } else {
        this.welcomeHero()
      }
      if (this.linkedChannels().length > 0) {
        Card() {
          Text(t('Подключена история: {0}', this.linkedChannels().join(t(' и ')))).fontSize(BODY_SIZE)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          Text(t('Мы сопоставили её с подтверждённым номером телефона, поэтому заказы, визиты и ремонты также отображаются здесь.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
      }
      HomeBenefits({ tiers: this.card?.tiers ?? [], askMaxibot: () => this.nav.pushPath({ name: 'Maxibot' }) })
      if (this.card !== null) {
        this.discountCard(this.card)
      }
    }
  }
}
