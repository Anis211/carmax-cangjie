import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { cardStatusLabel, errorText, lineLabel, submissionKey } from '../../core/AdminApi';
import { BoardBay, BoardCard, BoardColumn, BoardPart, BoardWorker, RepairBoard, WorkerLoad } from '../../core/AdminModels';
import { formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { caption, errorLine, sectionTitle } from '../../components/AdminKit';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

interface AssignBody {
  submissionKey: string;
  action: string;
  sessionId: number;
  workerId: number;
}

@Component
export struct AdminRepairs {
  @State board: RepairBoard | null = null;
  @State error: string = '';
  @State loading: boolean = false;
  @State target: BoardCard | null = null;
  @State picking: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    try {
      this.board = await api<RepairBoard>('GET', '/api/admin/workspace/repairs');
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.loading = false;
    }
  }

  async assign(action: string, worker: WorkerLoad): Promise<void> {
    const card = this.target;
    if (card === null || card.sessionId === null) {
      return;
    }
    this.picking = false;
    try {
      const body: AssignBody = { submissionKey: submissionKey(), action: action, sessionId: card.sessionId, workerId: worker.id };
      await api<Object>('POST', '/api/admin/workspace/repairs', body as Object as Record<string, Object>);
      promptAction.showToast({ message: action === 'assign_worker' ? t('Назначен: {0}', worker.name) : t('Подключён: {0}', worker.name) });
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  cardsOf(column: string): BoardCard[] {
    return (this.board?.cards ?? []).filter((card: BoardCard) => card.column === column);
  }

  @Builder
  workerSheet() {
    Scroll() {
      Column({ space: GAP }) {
        Text(this.target !== null ? t('Мастер для {0}', this.target.ref) : '').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.copy'))
        ForEach((this.board?.workers ?? []).filter((worker: WorkerLoad) => !worker.archived), (worker: WorkerLoad) => {
          Row({ space: GAP }) {
            Column({ space: 2 }) {
              Text(worker.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              caption(t('{0} · ремонтов {1}', worker.speciality, worker.activeRepairs))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text(t('Назначить')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              .onClick(() => this.assign('assign_worker', worker))
            Text(t('В помощь')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              .onClick(() => this.assign('share_worker', worker))
          }
          .width('100%')
        }, (worker: WorkerLoad) => `${worker.id}`)
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
  }

  @Builder
  boardCard(card: BoardCard) {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 2 }) {
          Text(`${card.ref}${card.box !== null ? t(' · бокс {0}', card.box) : ''}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy'))
          caption(`${card.vehicle.label ?? t('Автомобиль')}${card.vehicle.plate !== null ? ` · ${card.vehicle.plate}` : ''}`)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text(cardStatusLabel(card.status)).fontSize(CAPTION_SIZE)
          .fontColor(toneText(card.status === 'late_intake' ? 'danger' : 'info'))
      }
      .width('100%')
      caption(`${card.customer.name ?? t('Клиент')}${card.customer.phone !== null ? ` · ${card.customer.phone}` : ''}`)
      caption(card.reason)
      if (card.dueAt !== null && card.sessionId === null) {
        caption(t('Запись на {0}', formatDateTime(card.dueAt)))
      }
      if (card.worker !== null) {
        caption(t('Мастер: {0}{1}', card.worker.name, card.crew.length > 0 ? ` + ${card.crew.map((m: BoardWorker) => m.name).join(', ')}` : ''))
      }
      ForEach(card.parts.filter((part: BoardPart) => part.flags.blocking), (part: BoardPart) => {
        Text(`${part.name} · ${lineLabel(part.status)}`).fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
      }, (part: BoardPart) => `${part.id}`)
      if (card.sessionStatus === 'active') {
        Text(card.worker === null ? t('Назначить мастера ›') : t('Сменить или добавить мастера ›')).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.accent_text')).onClick(() => {
            this.target = card;
            this.picking = true;
          })
      }
    }
  }

  build() {
    NavDestination() {
      Refresh({ refreshing: $$this.loading }) {
        Scroll() {
          Column({ space: GAP }) {
            errorLine(this.error)
            if (this.board !== null) {
              Row({ space: 8 }) {
                ForEach(this.board.bays, (bay: BoardBay) => {
                  Column({ space: 2 }) {
                    Text(bay.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
                    Text(bay.cardId === null ? t('свободен') : (this.board?.cards.find((card: BoardCard) => card.id === bay.cardId)?.ref ?? ''))
                      .fontSize(BODY_SIZE).fontColor(bay.conflict ? toneText('danger') : $r('app.color.copy'))
                  }
                  .layoutWeight(1)
                }, (bay: BoardBay) => `${bay.number}`)
              }
              .width('100%')
              if (this.board.staleScheduled > 0) {
                caption(t('Записи в прошлом без приёмки: {0}', this.board.staleScheduled))
              }
              ForEach(this.board.columns, (column: BoardColumn) => {
                Column({ space: GAP }) {
                  sectionTitle(`${column.title} · ${this.cardsOf(column.id).length}`)
                  caption(column.hint)
                  ForEach(this.cardsOf(column.id), (card: BoardCard) => {
                    this.boardCard(card)
                  }, (card: BoardCard) => `${card.id}:${card.status}:${card.worker?.id ?? 0}:${card.crew.length}`)
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
              }, (column: BoardColumn) => column.id)
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
        }
        .align(Alignment.Top)
        .height('100%')
      }
      .onRefreshing(() => this.load())
      .bindSheet($$this.picking, this.workerSheet(), { detents: [SheetSize.MEDIUM, SheetSize.LARGE] })
    }
    .title(t('Работы в процессе'))
    .backgroundColor($r('app.color.ground'))
  }
}
