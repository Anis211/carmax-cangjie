import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { LoggedWork, SessionPage, VisitWork, WorkerChoice, WorkLogForm, WorkLogPart, WorkLogResult, WorkPart } from '../../core/RepairModels';
import { formatMoney, statusLabel } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

interface LogBody {
  action: string;
  serviceType: string;
  description: string;
  changedProposalItemIds: number[];
  shopStockParts: Object[];
  cost: string;
  assignedWorkerId: number;
  submissionKey: string;
}

interface NotifyBody {
  action: string;
  workId: number;
}

interface CostPatch {
  cost: string;
}

interface WorkChange {
  submissionKey: string;
  operation: string;
  workId: string;
  patch?: CostPatch;
}

@Component
export struct SessionWorks {
  sessionId: number = 0;
  @Prop page: SessionPage;
  reload: () => void = () => {
  };
  @State form: WorkLogForm | null = null;
  @State name: string = '';
  @State description: string = '';
  @State cost: string = '';
  @State worker: string = '';
  @State parts: number[] = [];
  @State editing: string = '';
  @State newCost: string = '';
  @State busy: boolean = false;
  @State error: string = '';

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

  openForm(): void {
    this.run(async () => {
      const form = (await api<WorkLogResult>('GET', `/api/admin/sessions/${this.sessionId}/work`)).workLog;
      this.form = form;
      this.name = form.prefill.workName ?? '';
      this.description = form.prefill.description ?? '';
      this.cost = form.prefill.cost ?? '';
      this.worker = form.assignedWorkerId !== null ? `${form.assignedWorkerId}` : '';
      this.parts = form.parts.filter((part: WorkLogPart) => part.selected).map((part: WorkLogPart) => part.id);
    });
  }

  log(): void {
    const form = this.form;
    if (form === null) {
      return;
    }
    this.run(async () => {
      const body: LogBody = {
        action: 'log', serviceType: this.name.trim(), description: this.description.trim(), changedProposalItemIds: this.parts,
        shopStockParts: [], cost: this.cost.trim(), assignedWorkerId: Number(this.worker), submissionKey: form.submissionKey
      };
      const logged = await api<LoggedWork>('POST', `/api/admin/sessions/${this.sessionId}/work`,
        body as Object as Record<string, Object>);
      this.form = null;
      this.reload();
      promptAction.showDialog({
        message: t('Работа записана. Уведомить клиента?'),
        buttons: [{ text: t('Уведомить'), color: $r('app.color.accent') }, { text: t('Не сейчас'), color: $r('app.color.muted') }]
      }).then((answer: promptAction.ShowDialogSuccessResponse) => {
        if (answer.index === 0) {
          this.notify(logged.workId);
        }
      });
    });
  }

  notify(workId: number): void {
    this.run(async () => {
      const body: NotifyBody = { action: 'retry_notification', workId: workId };
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/work`, body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Клиент уведомлён') });
      this.reload();
    });
  }

  change(work: VisitWork, operation: string): void {
    this.run(async () => {
      const body: WorkChange = { submissionKey: submissionKey(), operation: operation, workId: work.id };
      if (operation === 'update') {
        const patch: CostPatch = { cost: this.newCost.trim() };
        body.patch = patch;
      }
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/repair-works`, body as Object as Record<string, Object>);
      this.editing = '';
      this.reload();
    });
  }

  workerChips(form: WorkLogForm): ChipOption[] {
    return form.workers.map((choice: WorkerChoice): ChipOption => {
      const option: ChipOption = { id: `${choice.id}`, label: choice.name };
      return option;
    });
  }

  togglePart(id: number): void {
    this.parts = this.parts.includes(id) ? this.parts.filter((part: number) => part !== id) : this.parts.concat([id]);
  }

  @Builder
  workCard(work: VisitWork) {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 2 }) {
          Text(work.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          caption(`${statusLabel(work.status)} · ${statusLabel(work.costStatus)}${work.assignedWorker.name !== null ?
            ` · ${work.assignedWorker.name}` : ''}`)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(formatMoney(work.cost)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
      }
      .width('100%')
      if (work.description !== '') {
        caption(work.description)
      }
      ForEach(work.parts, (part: WorkPart) => {
        caption(`• ${part.name} × ${part.quantity}${part.totalPrice > 0 ? ` · ${formatMoney(part.totalPrice)}` : ''}`)
      }, (part: WorkPart) => `${part.recordId}`)
      if (this.editing === work.id) {
        Row({ space: GAP }) {
          TextInput({ placeholder: t('Новая стоимость'), text: this.newCost }).type(InputType.Number).layoutWeight(1)
            .onChange((value: string) => {
              this.newCost = value;
            })
          Text(t('Сохранить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.change(work, 'update'))
        }
        .width('100%')
      }
      if (this.page.session.status === 'active') {
        Row({ space: GAP }) {
          if (work.notificationStatus !== 'notified') {
            Text(t('Уведомить клиента')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              .onClick(() => this.notify(work.recordId))
          }
          Text(t('Стоимость')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
            this.editing = work.id;
            this.newCost = `${work.cost}`;
          })
          if (work.parts.length === 0 && work.notificationStatus !== 'notified') {
            Text(t('Удалить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text')).onClick(() => this.change(work, 'delete'))
          }
        }
      }
    }
  }

  @Builder
  logForm(form: WorkLogForm) {
    Card() {
      Text(t('Новая работа')).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      TextInput({ placeholder: t('Работа'), text: this.name }).onChange((value: string) => {
        this.name = value;
      })
      TextInput({ placeholder: t('Описание'), text: this.description }).onChange((value: string) => {
        this.description = value;
      })
      TextInput({ placeholder: t('Стоимость, ₸'), text: this.cost }).type(InputType.Number).onChange((value: string) => {
        this.cost = value;
      })
      caption(t('Мастер'))
      ChipRow({ options: this.workerChips(form), selected: this.worker, onSelect: (id: string) => {
        this.worker = id;
      } })
      if (form.parts.length > 0) {
        caption(t('Заменённые детали'))
        ForEach(form.parts, (part: WorkLogPart) => {
          Row({ space: GAP }) {
            Checkbox().select(this.parts.includes(part.id)).onChange(() => this.togglePart(part.id))
            Text(`${part.name} × ${part.quantity}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
          }
        }, (part: WorkLogPart) => `${part.id}`)
      }
      caption(t('Сейчас по визиту: {0} ₸', form.currentVisitTotal))
      AppButton({ label: t('Записать работу'), loading: this.busy,
        ready: this.name.trim() !== '' && this.cost.trim() !== '' && this.worker !== '', action: () => this.log() })
      AppButton({ label: t('Отмена'), secondary: true, action: () => {
        this.form = null;
      } })
    }
  }

  build() {
    Column({ space: GAP }) {
      sectionTitle(t('Работы визита'))
      errorLine(this.error)
      if (this.page.session.currentWork.length === 0) {
        caption(t('Работ пока нет'))
      }
      ForEach(this.page.session.currentWork, (work: VisitWork) => {
        this.workCard(work)
      }, (work: VisitWork) => `${work.recordId}:${work.cost}:${work.notificationStatus}`)
      if (this.page.session.status === 'active') {
        if (this.form === null) {
          AppButton({ label: t('Добавить работу'), secondary: true, loading: this.busy, action: () => this.openForm() })
        } else {
          this.logForm(this.form)
        }
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
