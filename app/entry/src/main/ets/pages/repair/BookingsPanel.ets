import { t } from '../../core/I18n';
import { api } from '../../core/ApiClient';
import { errorText, withQuery } from '../../core/AdminApi';
import { BookingDetail, BookingPage, BookingResult, BookingSummary, OrderFamily, OrderItem, OrderPage, PastRepair,
  TodayBookings, VisitWork } from '../../core/RepairModels';
import { carTitle, formatDate, formatDateTime, formatMoney, statusLabel } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, SearchField, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { StatusPill } from '../../components/StatusPill';

const STATUSES: ChipOption[] = [
  { id: 'all', label: t('Все') }, { id: 'scheduled', label: t('Запланированы') }, { id: 'overdue', label: t('Просрочены') },
  { id: 'in-progress', label: t('В работе') }, { id: 'completed', label: t('Завершены') }, { id: 'cancelled', label: t('Отменены') }
];
const PAGE_SIZE = 20;
const ORDER_SCOPES: ChipOption[] = [{ id: 'today', label: t('Сегодня') }, { id: 'all', label: t('Все заказы') }];

function bookingCar(booking: BookingSummary): string {
  const car = carTitle(booking.car.make, booking.car.model, t('Автомобиль'));
  const plate = booking.car.licensePlate ?? null;
  return plate !== null ? `${car} · ${plate}` : car;
}

@Builder
export function bookingCard(booking: BookingSummary, open: (id: number) => void) {
  Card() {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(`${formatDateTime(booking.appointmentAt)} · ${booking.client.name ?? t('Клиент')}`).fontSize(BODY_SIZE)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        caption(bookingCar(booking))
        if (booking.payment !== null) {
          caption(t('Итого {0} · к оплате {1}', formatMoney(booking.payment.total), formatMoney(booking.payment.outstanding)))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      StatusPill({ status: booking.isOverdue ? 'overdue' : booking.status, label: booking.isOverdue ? t('Просрочена') : '' })
    }
    .width('100%')
    .onClick(() => open(booking.id))
  }
}

@Component
export struct BookingsPanel {
  @Consume('nav') nav: NavPathStack;
  @State today: TodayBookings | null = null;
  @State archive: BookingSummary[] = [];
  @State search: string = '';
  @State status: string = 'all';
  @State hasMore: boolean = false;
  @State pageOffset: number = 0;
  @State showArchive: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.loadToday();
  }

  async loadToday(): Promise<void> {
    try {
      this.today = await api<TodayBookings>('GET', '/api/admin/bookings');
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async loadArchive(reset: boolean): Promise<void> {
    try {
      const from = reset ? 0 : this.pageOffset;
      const page = await api<BookingPage>('GET', withQuery('/api/admin/bookings', [['scope', 'all'], ['offset', `${from}`],
        ['limit', `${PAGE_SIZE}`], ['search', this.search], ['status', this.status]]));
      this.archive = reset ? page.bookings : this.archive.concat(page.bookings);
      this.hasMore = page.hasMore;
      this.pageOffset = page.nextOffset;
      this.showArchive = true;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  open(id: number): void {
    this.nav.pushPath({ name: 'BookingDetail', param: id });
  }

  build() {
    Scroll() {
      Column({ space: GAP }) {
        SearchField({ placeholder: t('Клиент, телефон, VIN, госномер'), onSearch: (text: string) => {
          this.search = text;
          this.loadArchive(true);
        } })
        ChipRow({ options: STATUSES, selected: this.showArchive ? this.status : '', onSelect: (id: string) => {
          this.status = id;
          this.loadArchive(true);
        } })
        errorLine(this.error)
        if (this.showArchive) {
          Row() {
            sectionTitle(t('Все записи'))
            Blank()
            Text(t('Сегодня')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
              this.showArchive = false;
            })
          }
          .width('100%')
          ForEach(this.archive, (booking: BookingSummary) => {
            bookingCard(booking, (id: number) => this.open(id))
          }, (booking: BookingSummary) => `${booking.id}`)
          if (this.hasMore) {
            AppButton({ label: t('Показать ещё'), secondary: true, action: () => this.loadArchive(false) })
          }
        } else if (this.today !== null) {
          sectionTitle(t('Сегодня'))
          if (this.today.active.length === 0) {
            caption(t('Записей на сегодня нет'))
          }
          ForEach(this.today.active, (booking: BookingSummary) => {
            bookingCard(booking, (id: number) => this.open(id))
          }, (booking: BookingSummary) => `${booking.id}:${booking.status}`)
          if (this.today.completed.length > 0) {
            sectionTitle(t('Завершены сегодня'))
            ForEach(this.today.completed, (booking: BookingSummary) => {
              bookingCard(booking, (id: number) => this.open(id))
            }, (booking: BookingSummary) => `${booking.id}`)
          }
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

@Builder
export function orderCard(order: OrderFamily) {
  Card() {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(t('Заказ {0} · {1}', order.sourceId, formatMoney(order.total))).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.copy'))
        caption(`${order.client?.name ?? t('Клиент')} · ${formatDate(order.orderDate)}${order.reservationId !== null ? t(' · в визите') : ''}`)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      StatusPill({ status: order.status })
    }
    .width('100%')
    ForEach(order.items, (item: OrderItem) => {
      caption(`• ${item.name} × ${item.quantity} · ${statusLabel(item.status)}${item.paid ? t(' · оплачено') : ''}`)
    }, (item: OrderItem) => `${item.sourceItemId}`)
  }
}

@Component
export struct OrdersPanel {
  @State orders: OrderFamily[] = [];
  @State scope: string = 'today';
  @State hasMore: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load(true);
  }

  async load(reset: boolean): Promise<void> {
    try {
      const path = this.scope === 'today' ? '/api/admin/part-orders' : withQuery('/api/admin/part-orders',
        [['scope', 'all'], ['offset', reset ? '0' : `${this.orders.length}`], ['limit', `${PAGE_SIZE}`]]);
      const page = await api<OrderPage>('GET', path);
      this.orders = reset ? page.orders : this.orders.concat(page.orders);
      this.hasMore = page.hasMore;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  build() {
    Scroll() {
      Column({ space: GAP }) {
        ChipRow({ options: ORDER_SCOPES, selected: this.scope,
          onSelect: (id: string) => {
            this.scope = id;
            this.load(true);
          } })
        errorLine(this.error)
        if (this.orders.length === 0) {
          caption(t('Заказов нет'))
        }
        ForEach(this.orders, (order: OrderFamily) => {
          orderCard(order)
        }, (order: OrderFamily) => order.id)
        if (this.hasMore && this.scope === 'all') {
          AppButton({ label: t('Показать ещё'), secondary: true, action: () => this.load(false) })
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

@Component
export struct BookingDetailPage {
  bookingId: number = 0;
  @State booking: BookingDetail | null = null;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.booking = (await api<BookingResult>('GET', `/api/admin/bookings/${this.bookingId}`)).booking;
    } catch (e) {
      this.error = errorText(e);
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          if (this.booking !== null) {
            Text(`${this.booking.reservationCode} · ${formatDateTime(this.booking.appointmentAt)}`).fontSize(BODY_SIZE)
              .fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            StatusPill({ status: this.booking.isOverdue ? 'overdue' : this.booking.status,
              label: this.booking.isOverdue ? t('Просрочена') : '' })
            caption(`${this.booking.client.name ?? t('Клиент')} · ${this.booking.client.phone ?? ''}`)
            caption(bookingCar(this.booking))
            if (this.booking.payment !== null) {
              caption(t('Итого {0} · оплачено {1}', formatMoney(this.booking.payment.total), formatMoney(this.booking.payment.amountPaid)))
            }
            ForEach(this.booking.notes, (note: string) => {
              caption(t('Заметка: {0}', note))
            }, (note: string) => note)
            sectionTitle(t('Работы'))
            ForEach(this.booking.currentWork, (work: VisitWork) => {
              caption(`• ${work.name} · ${formatMoney(work.cost)} · ${statusLabel(work.status)}`)
            }, (work: VisitWork) => `${work.recordId}`)
            sectionTitle(t('Запчасти'))
            ForEach(this.booking.purchasedParts, (order: OrderFamily) => {
              orderCard(order)
            }, (order: OrderFamily) => order.id)
            if (this.booking.pastRepairs.length > 0) {
              sectionTitle(t('Прошлые ремонты'))
              ForEach(this.booking.pastRepairs, (repair: PastRepair) => {
                caption(`• ${formatDate(repair.appointmentAt)} · ${repair.name} · ${formatMoney(repair.cost)}`)
              }, (repair: PastRepair) => `${repair.reservationId}:${repair.id}`)
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
        .width('100%')
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Запись'))
    .backgroundColor($r('app.color.ground'))
  }
}
