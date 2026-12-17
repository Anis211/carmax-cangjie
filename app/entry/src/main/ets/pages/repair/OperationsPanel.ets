import { t } from '../../core/I18n';
import { api } from '../../core/ApiClient';
import { errorText } from '../../core/AdminApi';
import { DashboardSession, EarnedWork, OperationsDashboard, RecentOrder, WorkerEarning } from '../../core/RepairModels';
import { carTitle, formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, sectionTitle } from '../../components/AdminKit';
import { Card } from '../../components/Card';

const PERIODS: ChipOption[] = [
  { id: 'today', label: t('Сегодня') }, { id: 'week', label: t('7 дней') }, { id: 'month', label: t('30 дней') }, { id: 'all', label: t('Всё время') }
];
const PERCENT = 100;

function sessionLine(session: DashboardSession): string {
  const car = carTitle(session.car.make, session.car.model, t('Автомобиль'));
  const plate = session.car.plate ?? (session.car.vinTail !== null ? `…${session.car.vinTail}` : '');
  const minutes = session.durationMinutes !== null ? t(' · {0} мин', session.durationMinutes) : '';
  return `${car} ${plate}${session.boxNumber !== null ? t(' · бокс {0}', session.boxNumber) : ''}${minutes}`;
}

@Component
export struct OperationsPanel {
  @State period: string = 'today';
  @State dashboard: OperationsDashboard | null = null;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.dashboard = await api<OperationsDashboard>('GET', `/api/admin/dashboard?period=${this.period}`);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  build() {
    Scroll() {
      Column({ space: GAP }) {
        ChipRow({ options: PERIODS, selected: this.period, onSelect: (id: string) => {
          this.period = id;
          this.load();
        } })
        errorLine(this.error)
        if (this.dashboard !== null) {
          Row({ space: GAP }) {
            metric(formatMoney(this.dashboard.revenue.total), t('Выручка'))
            metric(formatMoney(this.dashboard.revenue.repair), t('Работы'))
            metric(formatMoney(this.dashboard.revenue.parts), t('Запчасти'))
          }
          Row({ space: GAP }) {
            metric(formatMoney(this.dashboard.parts.margin), t('Маржа запчастей'))
            metric(formatMoney(this.dashboard.parts.unpaid), t('Не оплачено'))
            metric(`${Math.round(this.dashboard.revenue.partsShare * PERCENT)}%`, t('Доля запчастей'))
          }
          Row({ space: GAP }) {
            metric(`${this.dashboard.repair.workCount}`, t('Работ'))
            metric(formatMoney(this.dashboard.repair.inProgress), t('В процессе'))
            metric(`${this.dashboard.parts.orderCount}`, t('Заказов'))
          }
          sectionTitle(t('В работе: {0}', this.dashboard.sessions.activeCount))
          ForEach(this.dashboard.sessions.active, (session: DashboardSession) => {
            caption(`• ${sessionLine(session)}${session.worker !== null ? ` · ${session.worker.name}` : ''}`)
          }, (session: DashboardSession) => `${session.id}`)
          sectionTitle(t('Завершено: {0}', this.dashboard.sessions.closedCount))
          ForEach(this.dashboard.sessions.closed, (session: DashboardSession) => {
            caption(`• ${formatDateTime(session.endedAt)} · ${sessionLine(session)}`)
          }, (session: DashboardSession) => `${session.id}`)
          sectionTitle(t('Заработок мастеров: {0}', formatMoney(this.dashboard.workers.totalEarned)))
          ForEach(this.dashboard.workers.workers, (worker: WorkerEarning) => {
            Card() {
              Row() {
                Text(worker.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
                Text(formatMoney(worker.earned)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              }
              .width('100%')
              caption(t('{0} · работ {1} · к выплате {2}', worker.speciality, worker.workCount, formatMoney(worker.outstanding)))
              ForEach(worker.works, (work: EarnedWork) => {
                caption(`• ${formatDateTime(work.completedAt)} · ${work.title ?? t('Работа')} · ${formatMoney(work.amount)}`)
              }, (work: EarnedWork) => work.workId)
            }
          }, (worker: WorkerEarning) => `${worker.id}`)
          sectionTitle(t('Последние заказы'))
          ForEach(this.dashboard.recentOrders, (order: RecentOrder) => {
            caption(t('• {0} · {1} · {2} поз. · {3}', order.sourceId, order.client.name ?? t('Клиент'), order.itemCount, formatMoney(order.total)))
          }, (order: RecentOrder) => `${order.recordId}`)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
      .width('100%')
    }
    .align(Alignment.Top)
    .height('100%')
  }
}
