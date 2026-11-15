import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { CarHistory, ImportedEntry, OrderItem, PartOrder, RepairPart, RepairWork, Visit } from '../../core/Models';
import { formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, PAGE_PADDING } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { fact } from '../../components/Fact';
import { EmptyState } from '../../components/EmptyState';
import { Skeleton } from '../../components/Skeleton';
import { StatusPill } from '../../components/StatusPill';

const HISTORY_SKELETON = [96, 160, 160];

@Component
export struct CarPage {
  @Consume('nav') nav: NavPathStack;
  @Prop carId: number = 0;
  @State history: CarHistory | null = null;
  @State error: string = '';
  @State rebinding: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.history = await api<CarHistory>('GET', `/api/account/vehicles/${this.carId}/history`);
    } catch (e) {
      this.error = (e as ApiError).message;
    }
  }

  async rebind(): Promise<void> {
    this.rebinding = true;
    try {
      await api<Object>('POST', `/api/account/vehicles/${this.carId}/binding`, { 'bound': true });
      promptAction.showToast({ message: 'Автомобиль снова в гараже' });
      this.load();
    } catch (e) {
      promptAction.showToast({ message: (e as ApiError).message });
    } finally {
      this.rebinding = false;
    }
  }

  @Builder
  part(part: RepairPart) {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(part.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        Text(`${part.quantity} шт.${part.arrival_date !== null ? ` · ${formatDate(part.arrival_date)}` : ''}`)
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Column({ space: 4 }) {
        Text(part.price_status === 'pending' ? 'Цена уточняется' : formatMoney(part.total_price))
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
        StatusPill({ status: part.status })
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
  }

  @Builder
  work(work: RepairWork) {
    Column({ space: 6 }) {
      Row() {
        Text(work.service_type).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          .layoutWeight(1)
        StatusPill({ status: work.status })
      }
      .width('100%')
      if (work.description !== null && work.description !== work.service_type) {
        Text(work.description).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      Text(`Работа: ${work.cost_status === 'pending' ? 'стоимость уточняется' : formatMoney(work.cost)}`)
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      if (work.parts.length === 0) {
        Text('Запчасти для этой работы не заказывались.').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      ForEach(work.parts, (part: RepairPart) => {
        this.part(part)
      }, (part: RepairPart) => `${part.id}`)
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ top: GAP })
    .border({ width: { top: 1 }, color: $r('app.color.line') })
  }

  @Builder
  page(history: CarHistory) {
    Card() {
      fact('VIN', history.car.vin)
      if (history.car.license_plate !== null) {
        fact('Госномер', history.car.license_plate)
      }
      if (history.car.mileage !== null) {
        fact('Пробег', `${history.car.mileage.toLocaleString('ru-RU')} км`)
      }
      AppButton({
        label: 'Ресурс запчастей', secondary: true,
        action: () => this.nav.pushPath({ name: 'CarParts', param: this.carId })
      })
      AppButton({
        label: 'Каталог для этой машины', secondary: true,
        action: () => this.nav.pushPath({ name: 'Catalog', param: history.car.vin })
      })
    }
    if (history.car.unbound_at !== null) {
      Card() {
        Text(`Автомобиль отвязан ${formatDate(history.car.unbound_at)}`).fontSize(BODY_SIZE)
          .fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        Text('Его нет в гараже, но вся история покупок и обслуживания сохранена.').fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.muted'))
        AppButton({ label: 'Привязать обратно', secondary: true, loading: this.rebinding, action: () => this.rebind() })
      }
    }
    if (history.visits.length === 0 && history.orders.length === 0 && history.imported.length === 0) {
      EmptyState({
        title: 'Записей пока нет',
        text: 'Здесь появятся все визиты, выполненные работы и установленные запчасти, как только вы приедете в сервис.'
      })
    }
    ForEach(history.visits, (visit: Visit) => {
      Card() {
        Text('Визит').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
        Row() {
          Text(formatDate(visit.date)).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy')).layoutWeight(1)
          StatusPill({ status: visit.status })
        }
        .width('100%')
        if (visit.works.length === 0) {
          Text('Работы по этому визиту ещё не зафиксированы.').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        ForEach(visit.works, (work: RepairWork) => {
          this.work(work)
        }, (work: RepairWork) => `${work.id}`)
      }
    }, (visit: Visit) => `${visit.id}`)
    ForEach(history.orders, (order: PartOrder) => {
      Card() {
        Text(`Заказ №${order.order_id} · ${formatDate(order.purchase_date)}`).fontSize(BODY_SIZE)
          .fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        ForEach(order.items, (item: OrderItem) => {
          Row() {
            Text(`${item.name} · ${item.quantity} шт.`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
              .layoutWeight(1)
            StatusPill({ status: item.status })
          }
          .width('100%')
        }, (item: OrderItem) => `${item.id}`)
      }
    }, (order: PartOrder) => `${order.id}`)
    if (history.imported.length > 0) {
      this.imported(history.imported)
    }
  }

  @Builder
  imported(entries: ImportedEntry[]) {
    Card() {
      Text('По VIN').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text('История до вас').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text('Перенесено из записей предыдущих владельцев. Не учитывается в вашей скидочной карте.')
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      ForEach(entries, (entry: ImportedEntry) => {
        Column({ space: 2 }) {
          Text(entry.title).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
          Text([entry.kind === 'work' ? 'Работа в сервисе' : entry.brand ?? '',
            entry.quantity !== null ? `${entry.quantity} шт.` : '', entry.date !== null ? formatDate(entry.date) : '']
            .filter((part: string) => part !== '').join(' · ')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
      }, (entry: ImportedEntry) => `${entry.id}`)
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.history !== null) {
            this.page(this.history)
          } else if (this.error !== '') {
            EmptyState({ title: 'Автомобиль не найден', text: this.error })
          } else {
            Skeleton({ blocks: HISTORY_SKELETON })
          }
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.history !== null ? `${this.history.car.make} ${this.history.car.model}` : 'История обслуживания')
    .backgroundColor($r('app.color.ground'))
  }
}
