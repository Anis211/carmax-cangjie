import { t } from '../../core/I18n';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { ArrivalCandidate, ArrivalOutcome, NamedRef, SessionList, SessionSummary, StartedSession } from '../../core/RepairModels';
import { carTitle, formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

const BOXES: number[] = [1, 2, 3, 4];
const NOTE_LINES = 3;

interface StartBody {
  action: string;
  reservationId: number;
  assignedWorkerId: number | null;
  boxNumber: number | null;
}

interface WalkInBody {
  action: string;
  submissionKey: string;
  name: string;
  phone: string;
  plate: string;
  make: string;
  model: string;
  boxNumber: number | null;
}

export function boxOptions(occupied: number[]): ChipOption[] {
  return BOXES.map((box: number): ChipOption => {
    const option: ChipOption = { id: `${box}`, label: occupied.includes(box) ? t('Бокс {0} · занят', box) : t('Бокс {0}', box) };
    return option;
  });
}

export function workerOptions(workers: NamedRef[]): ChipOption[] {
  return workers.map((worker: NamedRef): ChipOption => {
    const option: ChipOption = { id: `${worker.id}`, label: worker.name };
    return option;
  });
}

export function plateLine(session: SessionSummary): string {
  const car = carTitle(session.car.make, session.car.model, t('Автомобиль'));
  return session.car.licensePlate !== null ? `${car} · ${session.car.licensePlate}` : car;
}

@Component
export struct SessionsPanel {
  @Consume('nav') nav: NavPathStack;
  @State sessions: SessionSummary[] = [];
  @State text: string = '';
  @State outcome: ArrivalOutcome | null = null;
  @State box: string = '';
  @State worker: string = '';
  @State walkIn: boolean = false;
  @State name: string = '';
  @State phone: string = '';
  @State plate: string = '';
  @State make: string = '';
  @State model: string = '';
  @State busy: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.sessions = (await api<SessionList>('GET', '/api/admin/sessions')).sessions;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  open(id: number): void {
    this.nav.pushPath({ name: 'RepairSession', param: id });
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

  show(result: ArrivalOutcome): void {
    if (result.outcome === 'started' && result.sessionId !== undefined) {
      this.reset();
      this.open(result.sessionId);
      this.load();
      return;
    }
    this.outcome = result;
    this.box = result.boxNumber !== undefined && result.boxNumber !== null ? `${result.boxNumber}` : '';
    this.worker = result.assignedWorkerId !== undefined && result.assignedWorkerId !== null ? `${result.assignedWorkerId}` : '';
    if (result.walkIn !== undefined) {
      this.plate = result.walkIn.plate ?? '';
      this.make = result.walkIn.make ?? '';
      this.model = result.walkIn.model ?? '';
    }
  }

  reset(): void {
    this.outcome = null;
    this.walkIn = false;
    this.text = '';
    this.name = '';
    this.phone = '';
    this.plate = '';
    this.make = '';
    this.model = '';
  }

  resolve(): void {
    this.run(async () => {
      const body: Record<string, Object> = { 'action': 'resolve_arrival', 'text': this.text.trim() };
      this.show(await api<ArrivalOutcome>('POST', '/api/admin/sessions', body));
    });
  }

  pick(candidate: ArrivalCandidate): void {
    this.run(async () => {
      const body: Record<string, Object> = {
        'action': 'prepare_arrival_confirm', 'reservationId': candidate.reservationId, 'text': this.text.trim()
      };
      this.show(await api<ArrivalOutcome>('POST', '/api/admin/sessions', body));
    });
  }

  start(): void {
    const outcome = this.outcome;
    if (outcome === null || outcome.reservationId === undefined) {
      return;
    }
    this.run(async () => {
      const body: StartBody = {
        action: 'start_booking', reservationId: outcome.reservationId as number,
        assignedWorkerId: this.worker === '' ? null : Number(this.worker), boxNumber: this.box === '' ? null : Number(this.box)
      };
      const started = await api<StartedSession>('POST', '/api/admin/sessions', body as Object as Record<string, Object>);
      this.reset();
      this.open(started.sessionId);
      await this.load();
    });
  }

  createWalkIn(): void {
    this.run(async () => {
      const body: WalkInBody = {
        action: 'create_walk_in', submissionKey: submissionKey(), name: this.name.trim(), phone: this.phone.trim(),
        plate: this.plate.trim(), make: this.make.trim(), model: this.model.trim(),
        boxNumber: this.box === '' ? null : Number(this.box)
      };
      const started = await api<StartedSession>('POST', '/api/admin/sessions', body as Object as Record<string, Object>);
      this.reset();
      this.open(started.sessionId);
      await this.load();
    });
  }

  @Builder
  field(placeholder: string, value: string, change: (text: string) => void) {
    TextInput({ placeholder: placeholder, text: value })
      .borderRadius(CONTROL_RADIUS)
      .onChange(change)
  }

  @Builder
  confirmCard(outcome: ArrivalOutcome) {
    Card() {
      Text(`${outcome.plate ?? ''} · ${outcome.clientName ?? t('Клиент')}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      caption(outcome.carLabel ?? t('Автомобиль'))
      caption(t('Бокс'))
      ChipRow({ options: boxOptions(outcome.occupiedBoxes ?? []), selected: this.box, onSelect: (id: string) => {
        this.box = this.box === id ? '' : id;
      } })
      caption(t('Мастер'))
      ChipRow({ options: workerOptions(outcome.workers ?? []), selected: this.worker, onSelect: (id: string) => {
        this.worker = this.worker === id ? '' : id;
      } })
      AppButton({ label: t('Начать визит'), loading: this.busy, action: () => this.start() })
    }
  }

  @Builder
  walkInCard() {
    Card() {
      Text(t('Клиент без записи')).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      this.field(t('Имя клиента'), this.name, (value: string) => {
        this.name = value;
      })
      this.field(t('Телефон'), this.phone, (value: string) => {
        this.phone = value;
      })
      this.field(t('Госномер'), this.plate, (value: string) => {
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
      ChipRow({ options: boxOptions([]), selected: this.box, onSelect: (id: string) => {
        this.box = this.box === id ? '' : id;
      } })
      AppButton({ label: t('Открыть визит'), loading: this.busy,
        ready: this.name.trim() !== '' && this.phone.trim() !== '' && this.plate.trim() !== '',
        action: () => this.createWalkIn() })
    }
  }

  build() {
    Scroll() {
      Column({ space: GAP }) {
        sectionTitle(t('Прибытие'))
        TextArea({ placeholder: t('Например: «Камри 123ABC02 приехала в бокс 2, Ерлан»'), text: this.text })
          .height(BODY_SIZE * NOTE_LINES * 2)
          .onChange((value: string) => {
            this.text = value;
          })
        Row({ space: GAP }) {
          AppButton({ label: t('Разобрать'), loading: this.busy, ready: this.text.trim() !== '', action: () => this.resolve() })
            .layoutWeight(1)
          AppButton({ label: t('Без записи'), secondary: true, action: () => {
            this.walkIn = true;
            this.outcome = null;
          } }).layoutWeight(1)
        }
        errorLine(this.error)
        if (this.outcome !== null && this.outcome.outcome === 'confirm_required') {
          this.confirmCard(this.outcome)
        }
        if (this.outcome !== null && this.outcome.outcome === 'selection_required') {
          caption((this.outcome.candidates ?? []).length === 0 ? t('Запись не найдена — откройте визит без записи') :
            t('Выберите запись'))
          ForEach(this.outcome.candidates ?? [], (candidate: ArrivalCandidate) => {
            Card() {
              Text(`${candidate.plate} · ${candidate.clientName ?? t('Клиент')}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              caption(`${candidate.carLabel ?? t('Автомобиль')} · ${formatDateTime(candidate.appointmentAt)}`)
              Text(t('Выбрать ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.pick(candidate))
            }
          }, (candidate: ArrivalCandidate) => `${candidate.reservationId}`)
        }
        if (this.walkIn || (this.outcome !== null && this.outcome.outcome === 'selection_required')) {
          this.walkInCard()
        }
        Row() {
          sectionTitle(t('Визиты в работе'))
          Blank()
          Text(t('Обновить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.load())
        }
        .width('100%')
        if (this.sessions.length === 0) {
          caption(t('Активных визитов нет'))
        }
        ForEach(this.sessions, (session: SessionSummary) => {
          Card({ live: session.unreadCount > 0 }) {
            Row({ space: GAP }) {
              Column({ space: 2 }) {
                Text(plateLine(session)).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
                caption(`${session.client.name ?? t('Клиент')}${session.boxNumber !== null ? t(' · бокс {0}', session.boxNumber) : ''}`)
                caption(session.assignedWorker !== null ? t('Мастер: {0}', session.assignedWorker.name) : t('Мастер не назначен'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if (session.unreadCount > 0) {
                Text(`${session.unreadCount}`).fontSize(HEADING_SIZE).fontColor(toneText('danger'))
              }
              if (session.status === 'ended') {
                Text(t('Завершён')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              }
            }
            .width('100%')
            .onClick(() => this.open(session.id))
          }
        }, (session: SessionSummary) => `${session.id}:${session.updatedAt}:${session.unreadCount}`)
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
      .width('100%')
    }
    .align(Alignment.Top)
    .height('100%')
  }
}
