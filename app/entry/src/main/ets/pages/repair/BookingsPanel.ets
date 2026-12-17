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
  { id: 'all', label: 'Все' }, { id: 'scheduled', label: 'Запланированы' }, { id: 'overdue', label: 'Просрочены' },
  { id: 'in-progress', label: 'В работе' }, { id: 'completed', label: 'Завершены' }, { id: 'cancelled', label: 'Отменены' }
];
const PAGE_SIZE = 20;
const ORDER_SCOPES: ChipOption[] = [{ id: 'today', label: 'Сегодня' }, { id: 'all', label: 'Все заказы' }];

function bookingCar(booking: BookingSummary): string {
  const car = carTitle(booking.car.make, booking.car.model, 'Автомобиль');
  const plate = booking.car.licensePlate ?? null;
  return plate !== null ? `${car} · ${plate}` : car;
}

@Builder
export function bookingCard(booking: BookingSummary, open: (id: number) => void) {
  Card() {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(`${formatDateTime(booking.appointmentAt)} · ${booking.client.name ?? 'Клиент'}`).fontSize(BODY_SIZE)
          .fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        caption(bookingCar(booking))
        if (booking.payment !== null) {
          caption(`Итого ${formatMoney(booking.payment.total)} · к оплате ${formatMoney(booking.payment.outstanding)}`)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      StatusPill({ status: booking.isOverdue ? 'overdue' : booking.status, label: booking.isOverdue ? 'Просрочена' : '' })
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
        SearchField({ placeholder: 'Клиент, телефон, VIN, госномер', onSearch: (text: string) => {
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
            sectionTitle('Все записи')
            Blank()
            Text('Сегодня').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
              this.showArchive = false;
            })
          }
          .width('100%')
          ForEach(this.archive, (booking: BookingSummary) => {
            bookingCard(booking, (id: number) => this.open(id))
          }, (booking: BookingSummary) => `${booking.id}`)
          if (this.hasMore) {
            AppButton({ label: 'Показать ещё', secondary: true, action: () => this.loadArchive(false) })
          }
        } else if (this.today !== null) {
          sectionTitle('Сегодня')
          if (this.today.active.length === 0) {
            caption('Записей на сегодня нет')
          }
          ForEach(this.today.active, (booking: BookingSummary) => {
            bookingCard(booking, (id: number) => this.open(id))
          }, (booking: BookingSummary) => `${booking.id}:${booking.status}`)
          if (this.today.completed.length > 0) {
            sectionTitle('Завершены сегодня')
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
        Text(`Заказ ${order.sourceId} · ${formatMoney(order.total)}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.copy'))
        caption(`${order.client?.name ?? 'Клиент'} · ${formatDate(order.orderDate)}${order.reservationId !== null ? ' · в визите' : ''}`)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      StatusPill({ status: order.status })
    }
    .width('100%')
    ForEach(order.items, (item: OrderItem) => {
      caption(`• ${item.name} × ${item.quantity} · ${statusLabel(item.status)}${item.paid ? ' · оплачено' : ''}`)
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
          caption('Заказов нет')
        }
        ForEach(this.orders, (order: OrderFamily) => {
          orderCard(order)
        }, (order: OrderFamily) => order.id)
        if (this.hasMore && this.scope === 'all') {
          AppButton({ label: 'Показать ещё', secondary: true, action: () => this.load(false) })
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
              label: this.booking.isOverdue ? 'Просрочена' : '' })
            caption(`${this.booking.client.name ?? 'Клиент'} · ${this.booking.client.phone ?? ''}`)
            caption(bookingCar(this.booking))
            if (this.booking.payment !== null) {
              caption(`Итого ${formatMoney(this.booking.payment.total)} · оплачено ${formatMoney(this.booking.payment.amountPaid)}`)
            }
            ForEach(this.booking.notes, (note: string) => {
              caption(`Заметка: ${note}`)
            }, (note: string) => note)
            sectionTitle('Работы')
            ForEach(this.booking.currentWork, (work: VisitWork) => {
              caption(`• ${work.name} · ${formatMoney(work.cost)} · ${statusLabel(work.status)}`)
            }, (work: VisitWork) => `${work.recordId}`)
            sectionTitle('Запчасти')
            ForEach(this.booking.purchasedParts, (order: OrderFamily) => {
              orderCard(order)
            }, (order: OrderFamily) => order.id)
            if (this.booking.pastRepairs.length > 0) {
              sectionTitle('Прошлые ремонты')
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
    .title('Запись')
    .backgroundColor($r('app.color.ground'))
  }
}
