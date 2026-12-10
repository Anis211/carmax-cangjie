import { api } from '../../core/ApiClient';
import { errorText } from '../../core/AdminApi';
import { DashboardSession, EarnedWork, OperationsDashboard, RecentOrder, WorkerEarning } from '../../core/RepairModels';
import { carTitle, formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, sectionTitle } from '../../components/AdminKit';
import { Card } from '../../components/Card';

const PERIODS: ChipOption[] = [
  { id: 'today', label: 'Сегодня' }, { id: 'week', label: '7 дней' }, { id: 'month', label: '30 дней' }, { id: 'all', label: 'Всё время' }
];
const PERCENT = 100;

function sessionLine(session: DashboardSession): string {
  const car = carTitle(session.car.make, session.car.model, 'Автомобиль');
  const plate = session.car.plate ?? (session.car.vinTail !== null ? `…${session.car.vinTail}` : '');
  const minutes = session.durationMinutes !== null ? ` · ${session.durationMinutes} мин` : '';
  return `${car} ${plate}${session.boxNumber !== null ? ` · бокс ${session.boxNumber}` : ''}${minutes}`;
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
            metric(formatMoney(this.dashboard.revenue.total), 'Выручка')
            metric(formatMoney(this.dashboard.revenue.repair), 'Работы')
            metric(formatMoney(this.dashboard.revenue.parts), 'Запчасти')
          }
          Row({ space: GAP }) {
            metric(formatMoney(this.dashboard.parts.margin), 'Маржа запчастей')
            metric(formatMoney(this.dashboard.parts.unpaid), 'Не оплачено')
            metric(`${Math.round(this.dashboard.revenue.partsShare * PERCENT)}%`, 'Доля запчастей')
          }
          Row({ space: GAP }) {
            metric(`${this.dashboard.repair.workCount}`, 'Работ')
            metric(formatMoney(this.dashboard.repair.inProgress), 'В процессе')
            metric(`${this.dashboard.parts.orderCount}`, 'Заказов')
          }
          sectionTitle(`В работе: ${this.dashboard.sessions.activeCount}`)
          ForEach(this.dashboard.sessions.active, (session: DashboardSession) => {
            caption(`• ${sessionLine(session)}${session.worker !== null ? ` · ${session.worker.name}` : ''}`)
          }, (session: DashboardSession) => `${session.id}`)
          sectionTitle(`Завершено: ${this.dashboard.sessions.closedCount}`)
          ForEach(this.dashboard.sessions.closed, (session: DashboardSession) => {
            caption(`• ${formatDateTime(session.endedAt)} · ${sessionLine(session)}`)
          }, (session: DashboardSession) => `${session.id}`)
          sectionTitle(`Заработок мастеров: ${formatMoney(this.dashboard.workers.totalEarned)}`)
          ForEach(this.dashboard.workers.workers, (worker: WorkerEarning) => {
            Card() {
              Row() {
                Text(worker.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
                Text(formatMoney(worker.earned)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              }
              .width('100%')
              caption(`${worker.speciality} · работ ${worker.workCount} · к выплате ${formatMoney(worker.outstanding)}`)
              ForEach(worker.works, (work: EarnedWork) => {
                caption(`• ${formatDateTime(work.completedAt)} · ${work.title ?? 'Работа'} · ${formatMoney(work.amount)}`)
              }, (work: EarnedWork) => work.workId)
            }
          }, (worker: WorkerEarning) => `${worker.id}`)
          sectionTitle('Последние заказы')
          ForEach(this.dashboard.recentOrders, (order: RecentOrder) => {
            caption(`• ${order.sourceId} · ${order.client.name ?? 'Клиент'} · ${order.itemCount} поз. · ${formatMoney(order.total)}`)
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
