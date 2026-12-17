import { t } from '../../core/I18n';
import { api } from '../../core/ApiClient';
import { errorText, withQuery } from '../../core/AdminApi';
import { DayCard, DayLine, DayMethod, DayOverview, DayResult } from '../../core/AdminModels';
import { formatDate, formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, errorLine, metric, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

const DAY_MS = 86400000;

function shiftDate(date: string, days: number): string {
  const moved = new Date(new Date(`${date}T12:00:00Z`).getTime() + days * DAY_MS);
  return moved.toISOString().slice(0, 10);
}

@Component
export struct AdminDay {
  @State date: string = '';
  @State today: string = '';
  @State day: DayOverview | null = null;
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    this.load('');
  }

  async load(date: string): Promise<void> {
    this.loading = true;
    try {
      const result = await api<DayResult>('GET', withQuery('/api/admin/workspace/general', [['date', date]]));
      this.day = result.day;
      this.today = result.today;
      this.date = result.day.date;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.loading = false;
    }
  }

  @Builder
  dayCard(card: DayCard) {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 2 }) {
          Text(`${card.kind === 'repair' ? t('Ремонт') : t('Заказ')} ${card.ref.replace(t('Заказ '), '')}`).fontSize(BODY_SIZE)
            .fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          caption(`${card.stage} · ${formatDateTime(card.at)}`)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (card.money !== null) {
          Text(formatMoney(card.money.total)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        }
      }
      .width('100%')
      caption([card.customer.name ?? '', card.customer.phone ?? '', card.vehicle.label ?? '', card.vehicle.plate ?? '']
        .filter((part: string) => part !== '').join(' · '))
      if (card.workers.length > 0) {
        caption(t('Мастера: {0}', card.workers.join(', ')))
      }
      ForEach(card.lines, (line: DayLine) => {
        Row() {
          Text(`${line.kind === 'work' ? t('Работа') : t('Деталь')}: ${line.name} × ${line.quantity}`).fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.copy')).layoutWeight(1)
          Text(line.unitPrice === null ? t('цена уточняется') : formatMoney(line.unitPrice * line.quantity))
            .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        .width('100%')
      }, (line: DayLine) => line.id)
      if (card.money !== null) {
        caption(t('{0} · оплачено {1} · остаток {2}', card.money.stateLabel, formatMoney(card.money.paid), formatMoney(card.money.outstanding)))
      }
    }
  }

  build() {
    NavDestination() {
      Refresh({ refreshing: $$this.loading }) {
        Scroll() {
          Column({ space: GAP }) {
            Row({ space: GAP }) {
              AppButton({ label: '‹', secondary: true, action: () => this.load(shiftDate(this.date, -1)) }).width(56)
              Text(this.date === '' ? '' : formatDate(this.date)).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.copy')).layoutWeight(1).textAlign(TextAlign.Center)
              AppButton({ label: '›', secondary: true, ready: this.date !== this.today,
                action: () => this.load(shiftDate(this.date, 1)) }).width(56)
            }
            .width('100%')
            errorLine(this.error)
            if (this.day !== null) {
              Row({ space: GAP }) {
                metric(`${this.day.totals.repairs}`, t('ремонтов'))
                metric(`${this.day.totals.orders}`, t('заказов без ремонта'))
              }
              .width('100%')
              Row({ space: GAP }) {
                metric(formatMoney(this.day.totals.total), t('начислено'))
                metric(formatMoney(this.day.totals.outstanding), t('к оплате'))
              }
              .width('100%')
              ForEach(this.day.totals.methods, (method: DayMethod) => {
                caption(`${method.label}: ${formatMoney(method.amount)}`)
              }, (method: DayMethod) => method.method)
              sectionTitle(t('Карточки дня'))
              if (this.day.cards.length === 0) {
                caption(t('В этот день не было заказов и ремонтов.'))
              }
              ForEach(this.day.cards, (card: DayCard) => {
                this.dayCard(card)
              }, (card: DayCard) => card.key)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
        }
        .align(Alignment.Top)
        .height('100%')
      }
      .onRefreshing(() => this.load(this.date))
    }
    .title(t('Общая'))
    .backgroundColor($r('app.color.ground'))
  }
}
