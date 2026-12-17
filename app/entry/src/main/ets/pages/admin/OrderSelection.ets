import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { DemoOutcome, OpenedSearch, SelectionItem, SelectionPage, SelectionVehicle } from '../../core/RepairModels';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, errorLine, metric, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

interface VehicleBody {
  kind: string;
  vin: string;
}

interface SearchBody {
  submissionKey: string;
  vehicle: VehicleBody;
}

@Component
export struct OrderSelection {
  @Consume('nav') nav: NavPathStack;
  orderId: number = 0;
  @State page: SelectionPage | null = null;
  @State busy: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.page = await api<SelectionPage>('GET', `/api/admin/workspace/orders/${this.orderId}/selection`);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async run(work: () => Promise<void>): Promise<void> {
    this.busy = true;
    try {
      await work();
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  search(vehicle: SelectionVehicle): void {
    this.run(async () => {
      const body: SearchBody = { submissionKey: submissionKey(), vehicle: { kind: 'order', vin: vehicle.vin } };
      const opened = await api<OpenedSearch>('POST', `/api/admin/workspace/orders/${this.orderId}/parts-search`,
        body as Object as Record<string, Object>);
      if (opened.requestId !== null) {
        this.nav.pushPath({ name: 'PartsRequest', param: opened.requestId });
      }
    });
  }

  change(item: SelectionItem, quantity: number): void {
    this.run(async () => {
      const body: Record<string, Object> = quantity === 0 ?
        { 'action': 'remove', 'submissionKey': submissionKey(), 'itemId': item.id } :
        { 'action': 'set_quantity', 'submissionKey': submissionKey(), 'itemId': item.id, 'quantity': quantity };
      await api<Object>('POST', `/api/admin/workspace/orders/${this.orderId}/selection`, body);
      await this.load();
    });
  }

  demo(): void {
    this.run(async () => {
      const body: Record<string, Object> = { 'action': 'confirm_demo' };
      const outcome = await api<DemoOutcome>('POST', `/api/admin/workspace/orders/${this.orderId}/demo-order`, body);
      promptAction.showToast({ message: outcome.message });
    });
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          if (this.page !== null) {
            sectionTitle(t('Поиск по автомобилю заказа'))
            if (this.page.context.vehicles.length === 0) {
              caption(t('В заказе нет VIN — подбор по каталогу недоступен'))
            }
            ForEach(this.page.context.vehicles, (vehicle: SelectionVehicle) => {
              Card() {
                Text(`${vehicle.label ?? t('Автомобиль')} · ${vehicle.vin}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                Text(t('Искать позиции заказа ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                  .onClick(() => this.search(vehicle))
              }
            }, (vehicle: SelectionVehicle) => vehicle.key)
            sectionTitle(t('Корзина подбора'))
            Row({ space: GAP }) {
              metric(`${this.page.cart.itemCount}`, t('Штук'))
              metric(formatMoney(this.page.cart.costTotal), t('Закупка'))
              metric(formatMoney(this.page.cart.customerTotal), t('Клиенту'))
            }
            ForEach(this.page.cart.items, (item: SelectionItem) => {
              Card() {
                Text(`${item.brand} ${item.article}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
                caption(`${item.name}${item.linePrice !== null ? ` · ${formatMoney(item.linePrice)}` : ''}`)
                Row({ space: GAP }) {
                  Text('−').fontSize(BODY_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.change(item, item.quantity - 1))
                  Text(`${item.quantity}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                  Text('+').fontSize(BODY_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.change(item, item.quantity + 1))
                  Blank()
                  Text(t('Убрать')).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text')).onClick(() => this.change(item, 0))
                }
                .width('100%')
              }
            }, (item: SelectionItem) => `${item.id}:${item.quantity}`)
            if (this.page.cart.items.length > 0) {
              AppButton({ label: t('Предпросмотр заказа поставщику'), loading: this.busy, action: () => this.demo() })
              caption(t('Демонстрационный режим — заказ поставщику не отправляется'))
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
    .title(t('Подбор для заказа'))
    .backgroundColor($r('app.color.ground'))
    .onShown(() => this.load())
  }
}
