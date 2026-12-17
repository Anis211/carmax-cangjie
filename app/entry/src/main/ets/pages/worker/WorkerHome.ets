import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api, signOut } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { RequestLine, WorkerBays, WorkerPartsRequest, WorkerRepairDetail, WorkerRepairResult, WorkerRepairRow,
  WorkerRepairs, WorkerReport, WorkerWork } from '../../core/RepairModels';
import { carTitle, formatDateTime, statusLabel } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, KICKER_SIZE, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';
import { boxOptions } from '../repair/SessionsPanel';

const STAGES: ChipOption[] = [
  { id: 'diagnostics', label: t('Диагностика') }, { id: 'in_repair', label: t('В ремонте') }, { id: 'waiting_parts', label: t('Ждём запчасти') },
  { id: 'testing', label: t('Проверка') }, { id: 'ready', label: t('Готово к выдаче') }
];

interface WalkInCustomer {
  name: string;
  phone: string;
}

interface WalkInVehicle {
  plate: string;
  make: string;
  model: string;
}

interface WalkInBody {
  submissionKey: string;
  customer: WalkInCustomer;
  vehicle: WalkInVehicle;
  boxNumber: number | null;
}

interface CreatedRepair {
  id: number;
}

interface WalkInResult {
  repair: CreatedRepair;
}

interface PartLine {
  name: string;
  quantity: number | null;
}

interface PartsBody {
  action: string;
  submissionKey: string;
  lines: PartLine[];
}

function vehicleLine(row: WorkerRepairRow): string {
  const car = carTitle(row.vehicle.make, row.vehicle.model, t('Автомобиль'));
  return row.vehicle.plate !== null ? `${car} · ${row.vehicle.plate}` : car;
}

@Component
export struct WorkerHome {
  @Consume('nav') nav: NavPathStack;
  @State data: WorkerRepairs | null = null;
  @State walkIn: boolean = false;
  @State name: string = '';
  @State phone: string = '';
  @State plate: string = '';
  @State make: string = '';
  @State model: string = '';
  @State box: string = '';
  @State busy: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.data = await api<WorkerRepairs>('GET', '/api/worker/repairs');
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  create(): void {
    this.busy = true;
    const body: WalkInBody = {
      submissionKey: submissionKey(), customer: { name: this.name.trim(), phone: this.phone.trim() },
      vehicle: { plate: this.plate.trim(), make: this.make.trim(), model: this.model.trim() },
      boxNumber: this.box === '' ? null : Number(this.box)
    };
    api<WalkInResult>('POST', '/api/worker/repairs', body as Object as Record<string, Object>).then((result: WalkInResult) => {
      this.walkIn = false;
      this.nav.pushPath({ name: 'WorkerRepair', param: result.repair.id });
      this.load();
    }).catch((e: Object) => {
      this.error = errorText(e);
    }).finally(() => {
      this.busy = false;
    });
  }

  build() {
    Scroll() {
      Column({ space: GAP }) {
        Text('CARMAX').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
        Text(this.data !== null ? this.data.worker.name : t('Мастер')).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.copy'))
        errorLine(this.error)
        Row() {
          sectionTitle(t('Мои ремонты'))
          Blank()
          Text(t('Обновить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.load())
        }
        .width('100%')
        ForEach(this.data?.repairs ?? [], (row: WorkerRepairRow) => {
          Column() {
            Card() {
              Text(vehicleLine(row)).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              caption(`${row.customerName ?? t('Клиент')}${row.boxNumber !== null ? t(' · бокс {0}', row.boxNumber) : ''} · ` +
                `${row.role === 'lead' ? t('ведущий мастер') : t('в помощь')} · ${statusLabel(row.status)}`)
              if (row.stage !== null) {
                Text(row.stage.label).fontSize(CAPTION_SIZE).fontColor(toneText('info'))
              }
            }
          }
          .onClick(() => this.nav.pushPath({ name: 'WorkerRepair', param: row.id }))
        }, (row: WorkerRepairRow) => `${row.id}:${row.status}:${row.stage?.key ?? ''}`)
        if (!this.walkIn) {
          AppButton({ label: t('Клиент без записи'), secondary: true, action: () => {
            this.walkIn = true;
          } })
        } else {
          Card() {
            TextInput({ placeholder: t('Имя клиента'), text: this.name }).onChange((value: string) => {
              this.name = value;
            })
            TextInput({ placeholder: t('Телефон'), text: this.phone }).onChange((value: string) => {
              this.phone = value;
            })
            TextInput({ placeholder: t('Госномер'), text: this.plate }).onChange((value: string) => {
              this.plate = value;
            })
            Row({ space: GAP }) {
              TextInput({ placeholder: t('Марка'), text: this.make }).layoutWeight(1).onChange((value: string) => {
                this.make = value;
              })
              TextInput({ placeholder: t('Модель'), text: this.model }).layoutWeight(1).onChange((value: string) => {
                this.model = value;
              })
            }
            ChipRow({ options: boxOptions(this.data?.bays.occupiedBoxes ?? []), selected: this.box, onSelect: (id: string) => {
              this.box = this.box === id ? '' : id;
            } })
            AppButton({ label: t('Начать ремонт'), loading: this.busy,
              ready: this.name.trim() !== '' && this.phone.trim() !== '' && this.plate.trim() !== '', action: () => this.create() })
          }
        }
        AppButton({ label: t('Выйти'), secondary: true, action: () => signOut() })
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
export struct WorkerRepair {
  sessionId: number = 0;
  @State repair: WorkerRepairDetail | null = null;
  @State bays: WorkerBays | null = null;
  @State note: string = '';
  @State workTitle: string = '';
  @State partName: string = '';
  @State partQuantity: string = '';
  @State lines: PartLine[] = [];
  @State busy: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      const result = await api<WorkerRepairResult>('GET', `/api/worker/repairs/${this.sessionId}`);
      this.repair = result.repair;
      this.bays = result.bays;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  send(body: Record<string, Object>, done: string): void {
    this.busy = true;
    body['submissionKey'] = submissionKey();
    api<WorkerRepairResult>('POST', `/api/worker/repairs/${this.sessionId}`, body).then((result: WorkerRepairResult) => {
      this.repair = result.repair;
      this.error = '';
      promptAction.showToast({ message: done });
    }).catch((e: Object) => {
      this.error = errorText(e);
    }).finally(() => {
      this.busy = false;
    });
  }

  addLine(): void {
    const count = Number(this.partQuantity);
    const line: PartLine = { name: this.partName.trim(), quantity: count >= 1 ? count : null };
    this.lines = this.lines.concat([line]);
    this.partName = '';
    this.partQuantity = '';
  }

  sendParts(): void {
    const body: PartsBody = { action: 'parts_request', submissionKey: submissionKey(), lines: this.lines };
    this.send(body as Object as Record<string, Object>, t('Список отправлен администратору'));
    this.lines = [];
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          if (this.repair !== null) {
            Text(vehicleLine(this.repair)).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            caption(`${this.repair.customer.name ?? t('Клиент')}${this.repair.customer.phone !== null ?
              ` · ${this.repair.customer.phone}` : ''}`)
            if (this.repair.status === 'active') {
              sectionTitle(t('Этап'))
              ChipRow({ options: STAGES, selected: this.repair.stage?.key ?? '', onSelect: (id: string) => {
                this.send({ 'action': 'stage', 'stage': id }, t('Этап отмечен'));
              } })
              sectionTitle(t('Бокс'))
              ChipRow({ options: boxOptions(this.bays?.occupiedBoxes ?? []), selected: `${this.repair.boxNumber ?? ''}`,
                onSelect: (id: string) => {
                  this.send({ 'action': 'move_box', 'boxNumber': Number(id) }, t('Бокс {0}', id));
                } })
              sectionTitle(t('Отчёт'))
              TextArea({ placeholder: t('Что сделано или замечено'), text: this.note }).onChange((value: string) => {
                this.note = value;
              })
              Row({ space: GAP }) {
                AppButton({ label: t('Заметка'), secondary: true, ready: this.note.trim() !== '', action: () => {
                  this.send({ 'action': 'note', 'text': this.note.trim() }, t('Заметка добавлена'));
                  this.note = '';
                } }).layoutWeight(1)
              }
              TextInput({ placeholder: t('Выполненная работа'), text: this.workTitle }).onChange((value: string) => {
                this.workTitle = value;
              })
              AppButton({ label: t('Отметить работу выполненной'), secondary: true, ready: this.workTitle.trim() !== '',
                action: () => {
                  this.send({ 'action': 'work_done', 'title': this.workTitle.trim(), 'text': this.note.trim() }, t('Работа отмечена'));
                  this.workTitle = '';
                } })
              sectionTitle(t('Нужны запчасти'))
              ForEach(this.lines, (line: PartLine, index: number) => {
                caption(`• ${line.name}${line.quantity !== null ? ` × ${line.quantity}` : ''}`)
              }, (line: PartLine, index: number) => `${index}:${line.name}`)
              Row({ space: GAP }) {
                TextInput({ placeholder: t('Деталь'), text: this.partName }).layoutWeight(2).onChange((value: string) => {
                  this.partName = value;
                })
                TextInput({ placeholder: t('Кол-во'), text: this.partQuantity }).type(InputType.Number).layoutWeight(1)
                  .onChange((value: string) => {
                    this.partQuantity = value;
                  })
                Text('+').fontSize(BODY_SIZE).fontColor($r('app.color.accent_text')).enabled(this.partName.trim().length >= 2)
                  .onClick(() => this.addLine())
              }
              .width('100%')
              AppButton({ label: t('Отправить администратору'), loading: this.busy, ready: this.lines.length > 0,
                action: () => this.sendParts() })
            }
            ForEach(this.repair.partsRequests, (request: WorkerPartsRequest) => {
              Card() {
                Text(t('Заявка №{0} · {1}', request.id, statusLabel(request.status))).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
                ForEach(request.lines, (line: RequestLine) => {
                  caption(`• ${line.name}`)
                }, (line: RequestLine) => `${line.id}`)
              }
            }, (request: WorkerPartsRequest) => `${request.id}:${request.status}`)
            if (this.repair.works.length > 0) {
              sectionTitle(t('Работы'))
              ForEach(this.repair.works, (work: WorkerWork) => {
                caption(`• ${work.title} · ${statusLabel(work.status)}${work.worker !== null ? ` · ${work.worker}` : ''}`)
              }, (work: WorkerWork) => `${work.id}`)
            }
            sectionTitle(t('Лента'))
            ForEach(this.repair.reports, (report: WorkerReport) => {
              Column({ space: 2 }) {
                caption(`${formatDateTime(report.createdAt)} · ${report.author ?? ''}`)
                Text(report.stage !== null ? t('Этап: {0}', report.stage.label) : `${report.title ?? ''}${report.title !== null &&
                  report.text !== null && report.text !== '' ? ' — ' : ''}${report.text ?? ''}`)
                  .fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              }
              .alignItems(HorizontalAlign.Start)
            }, (report: WorkerReport) => `${report.id}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
        .width('100%')
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Ремонт'))
    .backgroundColor($r('app.color.ground'))
  }
}
