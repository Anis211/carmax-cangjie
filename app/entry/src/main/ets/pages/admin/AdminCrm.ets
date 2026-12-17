import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { errorText, submissionKey, withQuery } from '../../core/AdminApi';
import { Conflict, ConflictResult, CustomerPage, CustomerRow, VehicleRef } from '../../core/AdminModels';
import { formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, SearchField, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

const CRM_CHIPS: ChipOption[] = [
  { id: 'all', label: t('Все') }, { id: 'active_orders', label: t('Активные заказы') }, { id: 'in_repair', label: t('В ремонте') },
  { id: 'account', label: t('С аккаунтом') }, { id: 'no_account', label: t('Без аккаунта') }, { id: 'inactive', label: t('Без активности') }
];
const PAGE_SIZE = 25;

@Component
export struct AdminCrm {
  @Consume('nav') nav: NavPathStack;
  @State page: CustomerPage | null = null;
  @State filter: string = 'all';
  @State query: string = '';
  @State pageOffset: number = 0;
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    this.load(0);
  }

  async load(offset: number): Promise<void> {
    this.loading = true;
    try {
      this.page = await api<CustomerPage>('GET', withQuery('/api/admin/workspace/crm',
        [['filter', this.filter], ['q', this.query], ['offset', `${offset}`]]));
      this.pageOffset = offset;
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
            AppButton({ label: t('Добавить клиента'), secondary: true, action: () => this.nav.pushPath({ name: 'AdminAddCustomer' }) })
            SearchField({ placeholder: t('Имя, телефон, VIN или госномер'), onSearch: (text: string) => {
              this.query = text;
              this.load(0);
            } })
            ChipRow({ options: CRM_CHIPS, selected: this.filter, onSelect: (id: string) => {
              this.filter = id;
              this.load(0);
            } })
            errorLine(this.error)
            if (this.page !== null && this.page.summary !== null) {
              Row({ space: GAP }) {
                metric(`${this.page.summary.total}`, t('клиентов'))
                metric(`${this.page.summary.withDebt}`, t('с долгом · {0}', formatMoney(this.page.summary.outstanding)))
              }
              .width('100%')
            }
            ForEach(this.page?.customers ?? [], (customer: CustomerRow) => {
              Column() {
                Card() {
                  Row({ space: GAP }) {
                    Text(customer.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
                    if (customer.account) {
                      Text(t('аккаунт')).fontSize(CAPTION_SIZE).fontColor(toneText('info'))
                    }
                  }
                  .width('100%')
                  caption(t('{0} · последняя активность {1}', customer.phone ?? t('без телефона'), formatDate(customer.lastActivity)))
                  ForEach(customer.vehicles, (vehicle: VehicleRef) => {
                    caption(`${vehicle.label ?? t('Автомобиль')}${vehicle.plate !== null ? ` · ${vehicle.plate}` : ''} · ${vehicle.vin ?? ''}`)
                  }, (vehicle: VehicleRef) => vehicle.vin ?? '')
                  caption(t('Заказов {0} (активных {1}) · ремонтов {2}', customer.orders, customer.activeOrders, customer.repairs) +
                    `${customer.balance.outstanding > 0 ? t(' · долг {0}', formatMoney(customer.balance.outstanding)) : ''}`)
                }
              }
              .onClick(() => this.nav.pushPath({ name: 'AdminCustomer', param: customer.id }))
            }, (customer: CustomerRow) => `${customer.id}`)
            if (this.page !== null) {
              Row({ space: GAP }) {
                AppButton({ label: t('Назад'), secondary: true, ready: this.pageOffset > 0,
                  action: () => this.load(Math.max(0, this.pageOffset - PAGE_SIZE)) }).layoutWeight(1)
                AppButton({ label: t('Дальше'), secondary: true, ready: this.pageOffset + PAGE_SIZE < this.page.total,
                  action: () => this.load(this.pageOffset + PAGE_SIZE) }).layoutWeight(1)
              }
              .width('100%')
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
        }
        .align(Alignment.Top)
        .height('100%')
      }
      .onRefreshing(() => this.load(this.pageOffset))
    }
    .title(t('Клиенты CRM'))
    .backgroundColor($r('app.color.ground'))
  }
}

interface NewVehicle {
  vin: string;
  make: string;
  model: string;
  year: string;
  plate: string;
}

interface NewCustomer {
  submissionKey: string;
  name: string;
  phone: string;
  email: string;
  notes: string;
  vehicles: NewVehicle[];
  acknowledgeConflicts: boolean;
}

interface CheckBody {
  phone: string;
  email: string;
  vins: string[];
}

interface VehicleBodyInner {
  vin: string;
  make: string;
  model: string;
  year: string;
  plate: string;
  acknowledgeConflicts: boolean;
}

interface VehicleBody {
  submissionKey: string;
  vehicle: VehicleBodyInner;
}

@Builder
function field(label: string, value: string, placeholder: string, type: InputType, change: (value: string) => void) {
  Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
  TextInput({ text: value, placeholder: placeholder })
    .type(type)
    .height(CONTROL_HEIGHT)
    .borderRadius(CONTROL_RADIUS)
    .onChange(change)
}

@Builder
function conflictList(conflicts: Conflict[]) {
  ForEach(conflicts, (conflict: Conflict) => {
    Text(`${conflict.blocking ? t('Совпадение') : t('Возможное совпадение')} (${conflict.kind === 'vin' ? `VIN ${conflict.vin ?? ''}` :
      conflict.kind === 'phone' ? t('телефон') : 'email'}): ${conflict.customer.name ?? t('клиент')} ${conflict.customer.phone ?? ''}`)
      .fontSize(CAPTION_SIZE).fontColor(toneText(conflict.blocking ? 'danger' : 'warning'))
  }, (conflict: Conflict) => `${conflict.kind}:${conflict.customer.id}:${conflict.vin ?? ''}`)
}

function conflictsOf(e: Object): Conflict[] {
  if (!(e instanceof ApiError)) {
    return [];
  }
  const details = e.data['details'] as Record<string, Object> | undefined;
  return details === undefined ? [] : ((details['conflicts'] as Conflict[] | undefined) ?? []);
}

@Component
export struct AdminAddCustomer {
  @Consume('nav') nav: NavPathStack;
  @State name: string = '';
  @State phone: string = '';
  @State email: string = '';
  @State notes: string = '';
  @State vin: string = '';
  @State make: string = '';
  @State model: string = '';
  @State year: string = '';
  @State plate: string = '';
  @State conflicts: Conflict[] = [];
  @State acknowledged: boolean = false;
  @State error: string = '';
  @State busy: boolean = false;
  submission: string = submissionKey();

  async check(): Promise<void> {
    try {
      const body: CheckBody = { phone: this.phone, email: this.email, vins: this.vin === '' ? [] : [this.vin] };
      this.conflicts = (await api<ConflictResult>('POST', '/api/admin/workspace/crm/check',
        body as Object as Record<string, Object>)).conflicts;
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async create(): Promise<void> {
    this.busy = true;
    try {
      const vehicles: NewVehicle[] = this.vin === '' ? [] :
        [{ vin: this.vin, make: this.make, model: this.model, year: this.year, plate: this.plate }];
      const body: NewCustomer = { submissionKey: this.submission, name: this.name, phone: this.phone, email: this.email,
        notes: this.notes, vehicles: vehicles, acknowledgeConflicts: this.acknowledged };
      await api<Object>('POST', '/api/admin/workspace/crm', body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Клиент добавлен') });
      this.nav.pop();
    } catch (e) {
      this.error = errorText(e);
      this.conflicts = conflictsOf(e);
      this.submission = submissionKey();
    } finally {
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 6 }) {
          field(t('Имя / ФИО'), this.name, t('Иван Иванов'), InputType.Normal, (value: string) => {
            this.name = value;
          })
          field(t('Телефон'), this.phone, '+7 701 000 00 00', InputType.PhoneNumber, (value: string) => {
            this.phone = value;
          })
          field('Email', this.email, t('необязательно'), InputType.Email, (value: string) => {
            this.email = value;
          })
          field(t('Комментарий'), this.notes, t('необязательно'), InputType.Normal, (value: string) => {
            this.notes = value;
          })
          sectionTitle(t('Автомобиль'))
          field('VIN', this.vin, t('17 символов'), InputType.Normal, (value: string) => {
            this.vin = value.toUpperCase();
          })
          field(t('Марка'), this.make, 'Toyota', InputType.Normal, (value: string) => {
            this.make = value;
          })
          field(t('Модель'), this.model, 'Camry', InputType.Normal, (value: string) => {
            this.model = value;
          })
          field(t('Год'), this.year, '2018', InputType.Number, (value: string) => {
            this.year = value;
          })
          field(t('Госномер'), this.plate, '123ABC01', InputType.Normal, (value: string) => {
            this.plate = value;
          })
          AppButton({ label: t('Проверить совпадения'), secondary: true, action: () => this.check() })
          conflictList(this.conflicts)
          if (this.conflicts.some((conflict: Conflict) => !conflict.blocking)) {
            Row({ space: 8 }) {
              Checkbox().select(this.acknowledged).onChange((value: boolean) => {
                this.acknowledged = value;
              })
              caption(t('Совпадения проверены, всё равно создать'))
            }
          }
          errorLine(this.error)
          AppButton({ label: t('Создать клиента'), loading: this.busy, ready: this.name !== '' && this.phone !== '',
            action: () => this.create() })
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Добавить клиента'))
    .backgroundColor($r('app.color.ground'))
  }
}

@Component
export struct AdminAddVehicle {
  @Consume('nav') nav: NavPathStack;
  @Prop customerId: number = 0;
  @State vin: string = '';
  @State make: string = '';
  @State model: string = '';
  @State year: string = '';
  @State plate: string = '';
  @State conflicts: Conflict[] = [];
  @State acknowledged: boolean = false;
  @State error: string = '';
  @State busy: boolean = false;
  submission: string = submissionKey();

  async save(): Promise<void> {
    this.busy = true;
    try {
      const body: VehicleBody = { submissionKey: this.submission, vehicle: { vin: this.vin, make: this.make, model: this.model,
        year: this.year, plate: this.plate, acknowledgeConflicts: this.acknowledged } };
      await api<Object>('POST', `/api/admin/workspace/crm/${this.customerId}/vehicles`, body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Автомобиль добавлен') });
      this.nav.pop();
    } catch (e) {
      this.error = errorText(e);
      this.conflicts = conflictsOf(e);
      this.submission = submissionKey();
    } finally {
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
      Column({ space: 6 }) {
        field('VIN', this.vin, t('17 символов'), InputType.Normal, (value: string) => {
          this.vin = value.toUpperCase();
        })
        field(t('Марка'), this.make, 'Toyota', InputType.Normal, (value: string) => {
          this.make = value;
        })
        field(t('Модель'), this.model, 'Camry', InputType.Normal, (value: string) => {
          this.model = value;
        })
        field(t('Год'), this.year, '2018', InputType.Number, (value: string) => {
          this.year = value;
        })
        field(t('Госномер'), this.plate, '123ABC01', InputType.Normal, (value: string) => {
          this.plate = value;
        })
        conflictList(this.conflicts)
        if (this.conflicts.length > 0) {
          Row({ space: 8 }) {
            Checkbox().select(this.acknowledged).onChange((value: boolean) => {
              this.acknowledged = value;
            })
            caption(t('VIN проверен, всё равно привязать'))
          }
        }
        errorLine(this.error)
        AppButton({ label: t('Добавить'), loading: this.busy, ready: this.vin.length === 17, action: () => this.save() })
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
    .title(t('Новый автомобиль'))
    .backgroundColor($r('app.color.ground'))
  }
}
