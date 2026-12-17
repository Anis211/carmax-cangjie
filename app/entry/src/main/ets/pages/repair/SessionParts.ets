import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { DraftItem, DraftResult, PartsDraft, PendingDecision, RequestLine, RequestStatus, SessionPage } from '../../core/RepairModels';
import { formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP } from '../../core/Theme';
import { caption, errorLine, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

const REQUEST_LABELS: Map<string, string> = new Map<string, string>([
  ['submitted', t('Ждёт администратора')], ['in_progress', t('Администратор подбирает')], ['resolved', t('Запчасти подобраны')],
  ['cancelled', t('Заявка отменена')]
]);

interface NewItem {
  name: string;
  quantity: number;
  position?: string;
  quantityUnspecified?: boolean;
}

interface AddBody {
  action: string;
  draftId: number;
  expectedVersion: number;
  item: NewItem;
}

interface RemoveBody {
  action: string;
  draftId: number;
  expectedVersion: number;
  localId: string;
}

interface PublishBody {
  draftId: number;
  version: number;
  submissionKey: string;
}

interface DecisionBody {
  itemId: number;
  action: string;
  mutationKey: string;
}

@Component
export struct SessionParts {
  sessionId: number = 0;
  @Prop page: SessionPage;
  reload: () => void = () => {
  };
  @State draft: PartsDraft | null = null;
  @State status: RequestStatus | null = null;
  @State name: string = '';
  @State quantity: string = '';
  @State partPosition: string = '';
  @State busy: boolean = false;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.draft = (await api<DraftResult>('GET', `/api/admin/sessions/${this.sessionId}/parts/draft`)).draft;
      this.status = await api<RequestStatus>('GET', `/api/admin/sessions/${this.sessionId}/parts/request`);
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
      await this.load();
    } finally {
      this.busy = false;
    }
  }

  add(): void {
    const draft = this.draft;
    if (draft === null) {
      return;
    }
    this.run(async () => {
      const count = Number(this.quantity);
      const item: NewItem = { name: this.name.trim(), quantity: count >= 1 ? count : 1 };
      if (this.partPosition.trim() !== '') {
        item.position = this.partPosition.trim();
      }
      if (!(count >= 1)) {
        item.quantityUnspecified = true;
      }
      const body: AddBody = { action: 'add', draftId: draft.id, expectedVersion: draft.version, item: item };
      this.draft = (await api<DraftResult>('PATCH', `/api/admin/sessions/${this.sessionId}/parts/draft`,
        body as Object as Record<string, Object>)).draft;
      this.name = '';
      this.quantity = '';
      this.partPosition = '';
    });
  }

  remove(item: DraftItem): void {
    const draft = this.draft;
    if (draft === null) {
      return;
    }
    this.run(async () => {
      const body: RemoveBody = { action: 'remove', draftId: draft.id, expectedVersion: draft.version, localId: item.localId };
      this.draft = (await api<DraftResult>('PATCH', `/api/admin/sessions/${this.sessionId}/parts/draft`,
        body as Object as Record<string, Object>)).draft;
    });
  }

  publish(): void {
    const draft = this.draft;
    if (draft === null) {
      return;
    }
    this.run(async () => {
      const body: PublishBody = { draftId: draft.id, version: draft.version, submissionKey: submissionKey() };
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/parts/request`, body as Object as Record<string, Object>);
      promptAction.showToast({ message: t('Список отправлен администратору') });
      await this.load();
    });
  }

  decide(decision: PendingDecision, action: string): void {
    this.run(async () => {
      const body: DecisionBody = { itemId: decision.id, action: action, mutationKey: submissionKey() };
      await api<Object>('POST', `/api/admin/sessions/${this.sessionId}/parts/decisions`, body as Object as Record<string, Object>);
      this.reload();
    });
  }

  itemLine(item: DraftItem): string {
    const quantity = item.quantityUnspecified === true ? t('кол-во не указано') : t('{0} шт', item.quantity);
    return `${item.name} · ${quantity}${item.position !== undefined ? ` · ${item.position}` : ''}`;
  }

  build() {
    Column({ space: GAP }) {
      sectionTitle(t('Список запчастей'))
      errorLine(this.error)
      if (this.draft !== null) {
        if (this.draft.items.length === 0) {
          caption(t('Список пуст'))
        }
        ForEach(this.draft.items, (item: DraftItem) => {
          Row({ space: GAP }) {
            Text(this.itemLine(item)).fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
            Text(t('Убрать')).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text')).onClick(() => this.remove(item))
          }
          .width('100%')
        }, (item: DraftItem) => item.localId)
        if (this.page.session.status === 'active') {
          TextInput({ placeholder: t('Деталь'), text: this.name }).onChange((value: string) => {
            this.name = value;
          })
          Row({ space: GAP }) {
            TextInput({ placeholder: t('Кол-во'), text: this.quantity }).type(InputType.Number).layoutWeight(1)
              .onChange((value: string) => {
                this.quantity = value;
              })
            TextInput({ placeholder: t('Сторона, место'), text: this.partPosition }).layoutWeight(2).onChange((value: string) => {
              this.partPosition = value;
            })
          }
          AppButton({ label: t('Добавить в список'), secondary: true, loading: this.busy, ready: this.name.trim() !== '',
            action: () => this.add() })
          AppButton({ label: t('Отправить администратору'), loading: this.busy, ready: this.draft.items.length > 0,
            action: () => this.publish() })
        }
      }
      if (this.status !== null && this.status.request !== null) {
        Card() {
          Text(t('Заявка №{0} · {1}', this.status.request.id, REQUEST_LABELS.get(this.status.request.status) ?? this.status.request.status))
            .fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
          caption(t('Отправлена {0}', formatDateTime(this.status.request.publishedAt)))
          ForEach(this.status.request.lines, (line: RequestLine) => {
            caption(`• ${line.name}${line.hasArticle ? t(' · артикул подобран') : ''}`)
          }, (line: RequestLine) => `${line.id}`)
          if (this.status.unpublishedChanges) {
            Text(t('В списке есть изменения, которые администратор ещё не видел')).fontSize(CAPTION_SIZE)
              .fontColor($r('app.color.warning_text'))
          }
        }
      }
      if (this.page.pendingDecisions.length > 0) {
        sectionTitle(t('Ждут решения'))
        ForEach(this.page.pendingDecisions, (decision: PendingDecision) => {
          Card() {
            Text(decision.partName).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
            if (decision.status === 'keep_old') {
              caption(t('Клиент попросил оставить старую деталь'))
              Text(t('Старая деталь подходит')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.decide(decision, 'mark_reusable'))
            } else {
              caption(t('Подходящих аналогов не нашлось'))
              Text(t('Ищем вручную')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .onClick(() => this.decide(decision, 'note_manual_sourcing'))
            }
          }
        }, (decision: PendingDecision) => `${decision.id}`)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
