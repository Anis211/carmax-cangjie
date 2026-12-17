import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { entryLabel, errorText, submissionKey, withQuery } from '../../core/AdminApi';
import { AssignableList, AssignableWork, JournalDay, JournalItem, JournalPayment, WorkerJournal, WorkerList,
  WorkerRow } from '../../core/AdminModels';
import { formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, SearchField, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

const STATUS_CHIPS: ChipOption[] = [{ id: 'active', label: t('Работают') }, { id: 'archived', label: t('Архив') }, { id: 'all', label: t('Все') }];
const ENTRY_CHIPS: ChipOption[] = [
  { id: 'assigned', label: t('Назначено') }, { id: 'in_progress', label: t('В работе') }, { id: 'paused', label: t('Пауза') },
  { id: 'completed', label: t('Завершено') }
];
const ACCOUNT_LABELS: Map<string, string> = new Map<string, string>([
  ['none', t('без учётной записи')], ['pending', t('приглашение отправлено')], ['active', t('учётная запись активна')]
]);

@Component
export struct AdminWorkers {
  @Consume('nav') nav: NavPathStack;
  @State list: WorkerList | null = null;
  @State status: string = 'active';
  @State query: string = '';
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    try {
      this.list = await api<WorkerList>('GET', withQuery('/api/admin/workspace/workers', [['status', this.status], ['q', this.query]]));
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
            AppButton({ label: t('Новый мастер'), secondary: true, action: () => this.nav.pushPath({ name: 'AdminAddWorker' }) })
            SearchField({ placeholder: t('Имя, телефон или специализация'), onSearch: (text: string) => {
              this.query = text;
              this.load();
            } })
            ChipRow({ options: STATUS_CHIPS, selected: this.status, onSelect: (id: string) => {
              this.status = id;
              this.load();
            } })
            errorLine(this.error)
            if (this.list !== null) {
              Row({ space: GAP }) {
                metric(`${this.list.summary.active}`, t('мастеров · в работе {0}', this.list.summary.inProgress))
                metric(formatMoney(this.list.summary.accruedThisMonth), t('начислено за месяц · работ {0}', this.list.summary.completedThisMonth))
              }
              .width('100%')
              ForEach(this.list.workers, (worker: WorkerRow) => {
                Column() {
                  Card() {
                    Row() {
                      Text(worker.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
                      if (worker.archivedAt !== null) {
                        Text(t('архив')).fontSize(CAPTION_SIZE).fontColor(toneText('warning'))
                      }
                    }
                    .width('100%')
                    caption(`${worker.speciality ?? t('Специализация не указана')} · ${worker.phone ?? ''}`)
                    caption(ACCOUNT_LABELS.get(worker.accountStatus) ?? worker.accountStatus)
                    if (worker.current !== null) {
                      caption(t('Сейчас: {0} · {1}', worker.current.title, entryLabel(worker.current.status)))
                    }
                    caption(t('Открытых работ {0} · за месяц {1} · выплачено {2}', worker.openWorks, formatMoney(worker.accruedThisMonth), formatMoney(worker.totalPaid)))
                  }
                }
                .onClick(() => this.nav.pushPath({ name: 'AdminWorker', param: worker }))
              }, (worker: WorkerRow) => `${worker.id}`)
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
    .title(t('Мастера'))
    .backgroundColor($r('app.color.ground'))
  }
}

interface WorkerFields {
  name: string;
  phone: string;
  speciality: string;
  iin: string;
  email: string;
}

interface WorkerBody {
  submissionKey: string;
  worker: WorkerFields;
}

@Component
export struct AdminAddWorker {
  @Consume('nav') nav: NavPathStack;
  @State name: string = '';
  @State phone: string = '';
  @State speciality: string = '';
  @State iin: string = '';
  @State email: string = '';
  @State error: string = '';
  @State busy: boolean = false;
  submission: string = submissionKey();

  async save(): Promise<void> {
    this.busy = true;
    try {
      const body: WorkerBody = { submissionKey: this.submission, worker: { name: this.name, phone: this.phone,
        speciality: this.speciality, iin: this.iin, email: this.email } };
      await api<Object>('POST', '/api/admin/workspace/workers', body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Мастер добавлен, приглашение отправлено') });
      this.nav.pop();
    } catch (e) {
      this.error = errorText(e);
      this.submission = submissionKey();
    } finally {
      this.busy = false;
    }
  }

  @Builder
  input(label: string, value: string, type: InputType, change: (value: string) => void) {
    Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    TextInput({ text: value }).type(type).height(CONTROL_HEIGHT).borderRadius(CONTROL_RADIUS).onChange(change)
  }

  build() {
    NavDestination() {
      Column({ space: 6 }) {
        this.input(t('Имя'), this.name, InputType.Normal, (value: string) => {
          this.name = value;
        })
        this.input(t('Телефон'), this.phone, InputType.PhoneNumber, (value: string) => {
          this.phone = value;
        })
        this.input(t('Специализация'), this.speciality, InputType.Normal, (value: string) => {
          this.speciality = value;
        })
        this.input(t('ИИН'), this.iin, InputType.Number, (value: string) => {
          this.iin = value;
        })
        this.input('Email', this.email, InputType.Email, (value: string) => {
          this.email = value;
        })
        errorLine(this.error)
        AppButton({ label: t('Создать и пригласить'), loading: this.busy, action: () => this.save() })
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
    .title(t('Новый мастер'))
    .backgroundColor($r('app.color.ground'))
  }
}

interface EntryFields {
  workDate: string;
  description: string;
  status: string;
  startTime: string;
  endTime: string;
}

interface EntryBody {
  submissionKey: string;
  entry: EntryFields;
}

interface VoidReason {
  reason: string;
}

interface VoidBody {
  submissionKey: string;
  entryId: number;
  void: VoidReason;
}

interface PaymentFields {
  amount: string;
  date: string;
  description: string;
}

interface PaymentBody {
  submissionKey: string;
  payment: PaymentFields;
}

interface AssignBody {
  submissionKey: string;
  workId: number;
}

interface ActionBody {
  submissionKey: string;
  action: string;
}

interface IinResult {
  iin: string | null;
}

function todayIso(): string {
  const now = new Date();
  return `${now.getFullYear()}-${`${now.getMonth() + 1}`.padStart(2, '0')}-${`${now.getDate()}`.padStart(2, '0')}`;
}

@Component
export struct AdminWorker {
  @Prop worker: WorkerRow;
  @State journal: WorkerJournal | null = null;
  @State error: string = '';
  @State sheet: string = '';
  @State showing: boolean = false;
  @State description: string = '';
  @State entryStatus: string = 'completed';
  @State startTime: string = '';
  @State endTime: string = '';
  @State amount: string = '';
  @State paymentNote: string = '';
  @State works: AssignableWork[] = [];
  @State iin: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.journal = await api<WorkerJournal>('GET', `/api/admin/workspace/workers/${this.worker.id}/journal`);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async send(method: string, path: string, body: Object, done: string): Promise<void> {
    try {
      await api<Object>(method, path, body as Record<string, Object>);
      this.showing = false;
      promptAction.showToast({ message: done });
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  open(sheet: string): void {
    this.sheet = sheet;
    this.error = '';
    this.showing = true;
    if (sheet === 'assign') {
      api<AssignableList>('GET', '/api/admin/workspace/workers/assignable').then((list: AssignableList) => {
        this.works = list.works;
      }).catch((e: Object) => {
        this.error = errorText(e);
      });
    }
  }

  addEntry(): void {
    const body: EntryBody = { submissionKey: submissionKey(), entry: { workDate: todayIso(), description: this.description,
      status: this.entryStatus, startTime: this.startTime, endTime: this.endTime } };
    this.send('POST', `/api/admin/workspace/workers/${this.worker.id}/entries`, body, t('Запись добавлена'));
  }

  voidEntry(item: JournalItem): void {
    const body: VoidBody = { submissionKey: submissionKey(), entryId: item.entryId ?? 0, void: { reason: t('Аннулировано администратором') } };
    this.send('PATCH', `/api/admin/workspace/workers/${this.worker.id}/entries`, body, t('Запись аннулирована'));
  }

  pay(): void {
    const body: PaymentBody = { submissionKey: submissionKey(), payment: { amount: this.amount, date: todayIso(),
      description: this.paymentNote } };
    this.send('POST', `/api/admin/workspace/workers/${this.worker.id}/payments`, body, t('Выплата записана'));
  }

  assign(work: AssignableWork): void {
    const body: AssignBody = { submissionKey: submissionKey(), workId: work.workId };
    this.send('POST', `/api/admin/workspace/workers/${this.worker.id}/assign`, body, t('Работа назначена'));
  }

  archive(): void {
    const body: ActionBody = { submissionKey: submissionKey(), action: this.worker.archivedAt === null ? 'archive' : 'reactivate' };
    this.send('PATCH', `/api/admin/workspace/workers/${this.worker.id}`, body,
      this.worker.archivedAt === null ? t('Мастер в архиве') : t('Мастер снова в работе'));
  }

  async invite(): Promise<void> {
    try {
      await api<Object>('POST', `/api/admin/workspace/workers/${this.worker.id}/invite`);
      promptAction.showToast({ message: t('Код приглашения отправлен') });
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async revealIin(): Promise<void> {
    try {
      const body: ActionBody = { submissionKey: submissionKey(), action: 'reveal' };
      this.iin = (await api<IinResult>('POST', `/api/admin/workspace/workers/${this.worker.id}/iin`,
        body as Object as Record<string, Object>)).iin ?? '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  @Builder
  sheetContent() {
    Scroll() {
      Column({ space: GAP }) {
        if (this.sheet === 'entry') {
          Text(t('Запись в журнал')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          TextInput({ text: this.description, placeholder: t('Что сделано') }).height(CONTROL_HEIGHT).borderRadius(CONTROL_RADIUS)
            .onChange((value: string) => {
              this.description = value;
            })
          ChipRow({ options: ENTRY_CHIPS, selected: this.entryStatus, onSelect: (id: string) => {
            this.entryStatus = id;
          } })
          Row({ space: GAP }) {
            TextInput({ text: this.startTime, placeholder: t('Начало ЧЧ:ММ') }).layoutWeight(1).height(CONTROL_HEIGHT)
              .onChange((value: string) => {
                this.startTime = value;
              })
            TextInput({ text: this.endTime, placeholder: t('Конец ЧЧ:ММ') }).layoutWeight(1).height(CONTROL_HEIGHT)
              .onChange((value: string) => {
                this.endTime = value;
              })
          }
          AppButton({ label: t('Добавить запись'), action: () => this.addEntry() })
        } else if (this.sheet === 'payment') {
          Text(t('Выплата мастеру')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          TextInput({ text: this.amount, placeholder: t('Сумма, ₸') }).type(InputType.NUMBER_DECIMAL).height(CONTROL_HEIGHT)
            .onChange((value: string) => {
              this.amount = value;
            })
          TextInput({ text: this.paymentNote, placeholder: t('Комментарий') }).height(CONTROL_HEIGHT)
            .onChange((value: string) => {
              this.paymentNote = value;
            })
          AppButton({ label: t('Записать выплату'), action: () => this.pay() })
        } else {
          Text(t('Назначить работу')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          ForEach(this.works, (work: AssignableWork) => {
            Row({ space: GAP }) {
              Column({ space: 2 }) {
                Text(`${work.repair.ref} · ${work.title}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                caption(`${work.vehicle.label ?? ''} ${work.vehicle.plate ?? ''} · ${work.customer.name ?? ''}`)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text(t('Назначить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.assign(work))
            }
            .width('100%')
          }, (work: AssignableWork) => `${work.workId}`)
        }
        errorLine(this.error)
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Card() {
            Text(this.worker.name).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            caption(`${this.worker.speciality ?? ''} · ${this.worker.phone ?? ''}`)
            caption(t('ИИН {0}', this.iin !== '' ? this.iin : (this.worker.iinMasked ?? t('не указан'))))
            if (this.iin === '' && this.worker.iinMasked !== null) {
              Text(t('Показать ИИН')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.revealIin())
            }
            if (this.worker.accountStatus === 'pending') {
              Text(t('Отправить код приглашения ещё раз')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.invite())
            }
          }
          errorLine(this.error)
          if (this.journal !== null) {
            Row({ space: GAP }) {
              metric(`${this.journal.summary.completedTasks}`, t('завершено · записей {0}', this.journal.summary.records))
              metric(this.journal.summary.accrued !== null ? formatMoney(this.journal.summary.accrued) : '—', t('начислено за период'))
            }
            .width('100%')
            Row({ space: GAP }) {
              AppButton({ label: t('Запись'), secondary: true, action: () => this.open('entry') }).layoutWeight(1)
              AppButton({ label: t('Выплата'), secondary: true, action: () => this.open('payment') }).layoutWeight(1)
              AppButton({ label: t('Работа'), secondary: true, action: () => this.open('assign') }).layoutWeight(1)
            }
            .width('100%')
            if (this.journal.current.length > 0) {
              sectionTitle(t('Сейчас на мастере'))
              ForEach(this.journal.current, (work: AssignableWork) => {
                caption(`${work.repair.ref} · ${work.title} · ${entryLabel(work.status)}`)
              }, (work: AssignableWork) => `${work.workId}`)
            }
            sectionTitle(t('Журнал за неделю'))
            if (this.journal.days.length === 0) {
              caption(t('Записей нет.'))
            }
            ForEach(this.journal.days, (day: JournalDay) => {
              Column({ space: 6 }) {
                Text(formatDate(day.date)).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
                ForEach(day.items, (item: JournalItem) => {
                  Row({ space: GAP }) {
                    Column({ space: 2 }) {
                      Text(`${item.repair !== null ? `${item.repair.ref} · ` : ''}${item.work}`).fontSize(CAPTION_SIZE)
                        .fontColor(item.voided ? $r('app.color.muted') : $r('app.color.copy'))
                        .decoration({ type: item.voided ? TextDecorationType.LineThrough : TextDecorationType.None })
                      caption(`${entryLabel(item.status)}${item.startTime !== null ? ` · ${item.startTime}` : ''}` +
                        `${item.endTime !== null ? `–${item.endTime}` : ''}${item.accrual !== null ? ` · ${formatMoney(item.accrual)}` : ''}`)
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if (item.editable && item.entryId !== null) {
                      Text(t('Аннулировать')).fontSize(CAPTION_SIZE).fontColor(toneText('danger')).onClick(() => this.voidEntry(item))
                    }
                  }
                  .width('100%')
                }, (item: JournalItem) => `${item.id}:${item.voided}`)
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
            }, (day: JournalDay) => day.date)
            if (this.journal.payments.length > 0) {
              sectionTitle(t('Выплаты'))
              ForEach(this.journal.payments, (payment: JournalPayment) => {
                caption(`${formatDate(payment.day)} · ${formatMoney(payment.amount)}${payment.description !== null ? ` · ${payment.description}` : ''}`)
              }, (payment: JournalPayment) => payment.id)
            }
            AppButton({ label: this.worker.archivedAt === null ? t('Отправить в архив') : t('Вернуть из архива'), secondary: true,
              action: () => this.archive() })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
      .bindSheet($$this.showing, this.sheetContent(), { detents: [SheetSize.MEDIUM, SheetSize.LARGE] })
    }
    .title(t('Мастер'))
    .backgroundColor($r('app.color.ground'))
  }
}
