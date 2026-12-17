import { t } from '../../core/I18n';
import { LiveSession, SessionActivity, SessionPart, SessionWork } from '../../core/Models';
import { carTitle, formatDateTime, formatMoney, statusLabel } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { StatusPill } from '../../components/StatusPill';

const MARKER_SIZE = 28;
const STAGE_LABELS: Record<string, string> = {
  'current': t('Выполняется сейчас'), 'next': t('Следующая работа'), 'done': t('Выполнено'), 'queued': t('В очереди')
};

@Component
export struct SessionsTab {
  @Prop sessions: LiveSession[] = [];
  @State openId: number = 0;

  live(session: LiveSession): boolean {
    return session.status === 'active';
  }

  currentWork(session: LiveSession): SessionWork | null {
    return session.works.find((work: SessionWork) => work.id === session.process.current_work_id) ?? null;
  }

  nextWork(session: LiveSession): SessionWork | null {
    return session.works.find((work: SessionWork) => work.id === session.process.next_work_id) ?? null;
  }

  nowText(session: LiveSession): string {
    const current = this.currentWork(session);
    if (current !== null) {
      return current.name;
    }
    return this.live(session) ? t('Осмотр автомобиля и согласование плана') : t('Все работы по этому сеансу закрыты');
  }

  @Builder
  part(part: SessionPart) {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(part.brand ?? t('Бренд уточняется')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        Text(part.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        Text(t('{0} шт. · {1}', part.quantity, statusLabel(part.status))).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.copy_soft'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(part.price_status === 'pending' ? t('Цена уточняется') : formatMoney(part.price)).fontSize(CAPTION_SIZE)
        .fontColor($r('app.color.copy'))
    }
    .width('100%')
  }

  @Builder
  step(marker: string, stage: string, kicker: string, title: string, cost: string) {
    Row({ space: GAP }) {
      Text(marker)
        .width(MARKER_SIZE)
        .height(MARKER_SIZE)
        .borderRadius(MARKER_SIZE / 2)
        .textAlign(TextAlign.Center)
        .fontSize(CAPTION_SIZE)
        .fontWeight(FontWeight.Bold)
        .fontColor(stage === 'current' || stage === 'done' ? $r('app.color.on_accent') : $r('app.color.copy'))
        .backgroundColor(stage === 'current' || stage === 'done' ? $r('app.color.accent') : $r('app.color.panel_soft'))
      Column({ space: 2 }) {
        Text(kicker).fontSize(CAPTION_SIZE)
          .fontColor(stage === 'current' ? $r('app.color.accent_text') : $r('app.color.muted'))
        Text(title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(cost).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
    }
    .width('100%')
  }

  @Builder
  process(session: LiveSession) {
    Column({ space: GAP }) {
      Text(this.live(session) ? t('Сейчас в работе') : t('Сеанс завершён')).fontSize(CAPTION_SIZE)
        .fontColor($r('app.color.muted'))
      Text(this.nowText(session)).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      if (this.live(session) && this.nextWork(session) !== null) {
        Text(t('Далее: {0}', this.nextWork(session)?.name)).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      }
      Row({ space: GAP }) {
        Text(t('Работы:')).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
        Text(`${session.process.completed}`).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.copy')).contentTransition(new NumericTextTransition())
        Text(t('из {0}', session.process.total)).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
        Progress({ value: session.process.completed, total: Math.max(session.process.total, 1),
          type: ProgressType.Linear })
          .color($r('app.color.accent'))
          .layoutWeight(1)
          .accessibilityText(t('Выполнено работ: {0} из {1}', session.process.completed, session.process.total))
      }
      .width('100%')
      if (session.works.length === 0 && session.unassigned_parts.length === 0) {
        Text(this.live(session) ?
          t('Мастер осматривает автомобиль. План работ появится здесь сразу после согласования.') :
          t('По этому сеансу работы не записаны.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      ForEach(session.works, (work: SessionWork, index: number) => {
        Column({ space: 6 }) {
          this.step(work.stage === 'done' ? '✓' : `${index + 1}`, work.stage, STAGE_LABELS[work.stage], work.name,
            work.cost_status === 'pending' ? t('Цена уточняется') : formatMoney(work.cost))
          if (work.description !== '' && work.description !== work.name) {
            Text(work.description).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          }
          if (work.parts.length === 0) {
            Text(work.stage === 'done' ? t('Выполнено без замены запчастей.') : t('Запчасти для этой работы ещё не подобраны.'))
              .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          }
          ForEach(work.parts, (part: SessionPart) => {
            this.part(part)
          }, (part: SessionPart) => part.id)
        }
        .alignItems(HorizontalAlign.Start)
        .padding({ top: GAP })
        .border({ width: { top: 1 }, color: $r('app.color.line') })
      }, (work: SessionWork) => work.id)
      if (session.unassigned_parts.length > 0) {
        Column({ space: 6 }) {
          this.step('□', 'parts', t('Запчасти визита'), t('Куплено для автомобиля'), '')
          Text(t('Эти запчасти закуплены по вашему автомобилю, работа для них ещё не назначена.')).fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.muted'))
          ForEach(session.unassigned_parts, (part: SessionPart) => {
            this.part(part)
          }, (part: SessionPart) => part.id)
        }
        .alignItems(HorizontalAlign.Start)
        .padding({ top: GAP })
        .border({ width: { top: 1 }, color: $r('app.color.line') })
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  totals(session: LiveSession) {
    Column({ space: 4 }) {
      this.totalRow(t('Работы'), session.totals.repair)
      this.totalRow(t('Запчасти'), session.totals.parts)
      this.totalRow(t('Текущая сумма'), session.totals.total)
      if (session.totals.pending_lines > 0) {
        Text(t('Ещё не согласовано цен: {0}.', session.totals.pending_lines)).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.warning_text'))
      }
    }
    .padding({ top: GAP })
    .border({ width: { top: 1 }, color: $r('app.color.line') })
  }

  @Builder
  totalRow(label: string, value: number) {
    Row() {
      Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).layoutWeight(1)
      Text(formatMoney(value)).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
    }
    .width('100%')
  }

  @Builder
  activity(session: LiveSession) {
    Text(t('Ход ремонта')).fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
    ForEach(session.activity.slice().reverse(), (event: SessionActivity) => {
      Row({ space: GAP }) {
        Text(event.label).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
        Text(formatDateTime(event.created_at)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .width('100%')
    }, (event: SessionActivity) => `${event.id}`)
  }

  build() {
    Column({ space: GAP }) {
      Text(t('Ход работ в сервисе')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(t('Ремонты в реальном времени')).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      Text(t('Изменения появляются здесь сразу после сохранения мастером.')).fontSize(CAPTION_SIZE)
        .fontColor($r('app.color.muted'))
      if (this.sessions.length === 0) {
        EmptyState({ title: t('Сеансов ремонта пока нет'),
          text: t('Когда мастер Carmax начнёт сеанс, его ход появится здесь в реальном времени.') })
      }
      ForEach(this.sessions, (session: LiveSession) => {
        Card({ live: this.live(session) }) {
          Row() {
            Text(carTitle(session.vehicle.make, session.vehicle.model, t('Сеанс ремонта')))
              .fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
            StatusPill({ status: this.live(session) ? 'in-progress' : 'completed',
              label: this.live(session) ? t('В работе') : t('Завершён') })
          }
          .width('100%')
          if (this.openId !== session.id) {
            Text(t('Следующий этап')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            Text(session.next_step).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
            Text(formatDateTime(session.updated_at)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            AppButton({ label: this.live(session) ? t('Войти в сеанс') : t('Посмотреть сеанс'), secondary: true,
              action: () => this.openId = session.id })
          } else {
            this.process(session)
            this.totals(session)
            if (session.activity.length > 0) {
              this.activity(session)
            }
            AppButton({ label: t('Свернуть'), secondary: true, action: () => this.openId = 0 })
          }
        }
      }, (session: LiveSession) => `${session.id}:${session.updated_at}`)
    }
    .alignItems(HorizontalAlign.Start)
  }
}
