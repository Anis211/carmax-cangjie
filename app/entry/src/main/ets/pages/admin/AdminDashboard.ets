import { t } from '../../core/I18n';
import { api } from '../../core/ApiClient';
import { errorText, lineLabel, vendorLabel } from '../../core/AdminApi';
import { AttentionItem, Dashboard, ProcurementLine, SupplierStatus, WorkerLoad } from '../../core/AdminModels';
import { formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, errorLine, metric, sectionTitle } from '../../components/AdminKit';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

const ATTENTION_PAGES: Map<string, string> = new Map<string, string>([
  ['procurement', 'AdminOrders'], ['repairs', 'AdminRepairs']
]);
const SESSION_LABELS: Map<string, string> = new Map<string, string>([
  ['active', t('сессия активна')], ['expired', t('сессия истекла')], ['unknown', t('срок неизвестен')], ['none', t('нет входа')]
]);

@Component
export struct AdminDashboard {
  @Consume('nav') nav: NavPathStack;
  @State data: Dashboard | null = null;
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    try {
      this.data = await api<Dashboard>('GET', '/api/admin/workspace/dashboard');
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.loading = false;
    }
  }

  build() {
    NavDestination() {
      Refresh({ refreshing: $$this.loading }) {
        Scroll() {
          Column({ space: GAP }) {
            errorLine(this.error)
            if (this.data !== null) {
              Row({ space: GAP }) {
                metric(`${this.data.metrics.inRepair.count}`, t('в ремонте · боксов {0}/{1}', this.data.metrics.inRepair.bays, this.data.metrics.inRepair.bayTotal))
                metric(`${this.data.metrics.awaitingParts.count}`, t('ждут запчасти · просрочено {0}', this.data.metrics.awaitingParts.overdueLines))
              }
              .width('100%')
              Row({ space: GAP }) {
                metric(`${this.data.metrics.inTransit.lines}`, t('в пути · {0}', formatMoney(this.data.metrics.inTransit.value)))
                metric(`${this.data.metrics.ready.count}`, t('готово к выдаче · выдано сегодня {0}', this.data.metrics.ready.endedToday))
              }
              .width('100%')
              Row({ space: GAP }) {
                metric(formatMoney(this.data.metrics.revenueToday.total),
                  t('выручка сегодня · запчасти {0}', formatMoney(this.data.metrics.revenueToday.parts)))
                metric(formatMoney(this.data.metrics.receivable.outstanding),
                  t('долг клиентов · {0} клиентов', this.data.metrics.receivable.customers))
              }
              .width('100%')
              sectionTitle(t('Требует внимания'))
              if (this.data.attention.length === 0) {
                caption(t('Срочных задач нет.'))
              }
              ForEach(this.data.attention, (item: AttentionItem) => {
                Column() {
                  Card() {
                    Text(item.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor(toneText(item.tone))
                    caption(item.detail)
                    Text(`${item.action.label} ›`).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                  }
                }
                .onClick(() => {
                  const page = ATTENTION_PAGES.get(item.action.view);
                  if (page !== undefined) {
                    this.nav.pushPath({ name: page });
                  }
                })
              }, (item: AttentionItem) => item.id)
              if (this.data.staleScheduled > 0) {
                caption(t('Записи в прошлом без приёмки: {0}', this.data.staleScheduled))
              }
              sectionTitle(t('Поступает сегодня'))
              if (this.data.arriving.length === 0) {
                caption(t('На сегодня поставок нет.'))
              }
              ForEach(this.data.arriving, (line: ProcurementLine) => {
                Card() {
                  Text(line.part.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                  caption(`${lineLabel(line.status)} · ${vendorLabel(line.supplier)} · ${formatDateTime(line.eta)} · ${line.customer.name}`)
                }
              }, (line: ProcurementLine) => `${line.id}`)
              sectionTitle(t('Мастера'))
              ForEach(this.data.workers.filter((worker: WorkerLoad) => !worker.archived), (worker: WorkerLoad) => {
                Row() {
                  Text(worker.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
                  caption(t('ремонтов {0} · работ {1}', worker.activeRepairs, worker.worksInProgress))
                }
                .width('100%')
              }, (worker: WorkerLoad) => `${worker.id}`)
              sectionTitle(t('Поставщики'))
              ForEach(this.data.suppliers, (supplier: SupplierStatus) => {
                Row() {
                  Text(vendorLabel(supplier.code)).fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
                  caption(t('{0} · строк сегодня {1}', SESSION_LABELS.get(supplier.session.state) ?? supplier.session.state, supplier.linesToday))
                }
                .width('100%')
              }, (supplier: SupplierStatus) => supplier.code)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
        }
        .align(Alignment.Top)
        .height('100%')
      }
      .onRefreshing(() => this.load())
    }
    .title(t('Главная'))
    .backgroundColor($r('app.color.ground'))
  }
}
