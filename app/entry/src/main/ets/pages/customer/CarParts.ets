import { t } from '../../core/I18n';
import { api, ApiError } from '../../core/ApiClient';
import {
  CarHistory, LifespanEntry, LifespanEstimate, LifespanResult, RepairPart, RepairWork, Visit
} from '../../core/Models';
import { formatDate, statusTone } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, KICKER_SIZE, PAGE_PADDING } from '../../core/Theme';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { Skeleton } from '../../components/Skeleton';
import { StatusPill, toneText } from '../../components/StatusPill';

const BOARD_SKELETON = [96, 120, 120, 120];
const MAX_PARTS = 8;
const TRACK_HEIGHT = 8;

function replacementInterval(estimate: LifespanEstimate): string {
  if (estimate.min_km !== null && estimate.max_km !== null) {
    return t('Обычно заменяют через {0}–{1} км', estimate.min_km.toLocaleString('ru-RU'), estimate.max_km.toLocaleString('ru-RU'));
  }
  return t('Обычно заменяют через {0}–{1} мес.', estimate.months_min, estimate.months_max);
}

interface BoardRow {
  part: RepairPart;
  estimate: LifespanEstimate | null;
}

@Component
export struct CarParts {
  @Prop carId: number = 0;
  @State title: string = t('Ресурс запчастей');
  @State rows: BoardRow[] = [];
  @State loading: boolean = true;
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      const history = await api<CarHistory>('GET', `/api/account/vehicles/${this.carId}/history`);
      this.title = `${history.car.make} ${history.car.model}`;
      const parts: RepairPart[] = [];
      history.visits.forEach((visit: Visit) => visit.works.forEach((work: RepairWork) => {
        work.parts.forEach((part: RepairPart) => parts.push(part));
      }));
      const fitted = parts.slice(0, MAX_PARTS);
      const estimates = new Map<number, LifespanEstimate>();
      if (fitted.length > 0) {
        const result = await api<LifespanResult>('POST', `/api/account/vehicles/${this.carId}/part-lifespan`,
          { 'part_ids': fitted.map((part: RepairPart) => part.id) });
        result.estimates.forEach((entry: LifespanEntry) => estimates.set(entry.part_id, entry.estimate));
      }
      this.rows = fitted.map((part: RepairPart): BoardRow => {
        const estimate = estimates.get(part.id);
        return { part: part, estimate: estimate !== undefined && estimate.ok ? estimate : null };
      }).sort((a: BoardRow, b: BoardRow) => (b.estimate?.position ?? -1) - (a.estimate?.position ?? -1));
    } catch (e) {
      this.error = (e as ApiError).message;
    } finally {
      this.loading = false;
    }
  }

  @Builder
  track(estimate: LifespanEstimate) {
    Stack({ alignContent: Alignment.Start }) {
      Progress({ value: estimate.position * 100, total: 100, type: ProgressType.Linear })
        .style({ strokeWidth: TRACK_HEIGHT })
        .color(toneText(statusTone(estimate.state)))
        .width('100%')
      Divider()
        .vertical(true)
        .height(TRACK_HEIGHT * 2)
        .strokeWidth(2)
        .color($r('app.color.copy'))
        .position({ x: `${estimate.window_start * 100}%` })
    }
    .width('100%')
    Text(replacementInterval(estimate)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    Text(estimate.overview).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
  }

  @Builder
  row(row: BoardRow) {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 2 }) {
          Text(row.part.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          Text(t('Установлена {0}', formatDate(row.part.arrival_date))).fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.muted'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (row.estimate !== null) {
          StatusPill({ status: row.estimate.state, label: row.estimate.label })
        }
      }
      .width('100%')
      if (row.estimate !== null) {
        this.track(row.estimate)
      } else {
        Text(t('Оценка недоступна')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Text(t('Ресурс запчастей')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
          Text(t('Срок считается от даты установки при пробеге около 15 000 км в год. Это ориентир по графику, а не оценка состояния детали.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          if (this.loading) {
            Skeleton({ blocks: BOARD_SKELETON })
          } else if (this.error !== '') {
            EmptyState({ title: t('Не удалось загрузить'), text: this.error })
          } else if (this.rows.length === 0) {
            EmptyState({
              title: t('Установленных запчастей пока нет'),
              text: t('Ресурс появится после первой замены запчастей в сервисе Carmax.')
            })
          }
          ForEach(this.rows, (row: BoardRow) => {
            this.row(row)
          }, (row: BoardRow) => `${row.part.id}`)
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.title)
    .backgroundColor($r('app.color.ground'))
  }
}
