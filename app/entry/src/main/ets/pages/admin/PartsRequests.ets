import { api } from '../../core/ApiClient';
import { errorText, submissionKey, vendorLabel } from '../../core/AdminApi';
import { PartsRequestDetail, PartsRequestList, PartsRequestRow, RequestActionReply, RequestDetailLine,
  SearchCandidate } from '../../core/RepairModels';
import { formatDateTime, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, metric, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';

const SCOPES: ChipOption[] = [{ id: 'open', label: 'Открытые' }, { id: 'all', label: 'Все' }];
const STATUS_LABELS: Map<string, string> = new Map<string, string>([
  ['submitted', 'Новая заявка'], ['in_progress', 'В работе'], ['resolved', 'Подобрано'], ['cancelled', 'Отменена']
]);
const JOB_LABELS: Map<string, string> = new Map<string, string>([
  ['queued', 'В очереди'], ['running', 'Поиск'], ['found', 'Найдены варианты'], ['not_found', 'Ничего не найдено'],
  ['error', 'Ошибка'], ['cancelled', 'Отменено']
]);
const VERDICT_LABELS: Map<string, string> = new Map<string, string>([
  ['original', 'Оригинал по каталогу'], ['verified', 'Совместимость подтверждена'], ['unverified', 'Совместимость не проверена'],
  ['rejected', 'Проверка не пройдена']
]);
const POLL_MS = 4000;

@Component
export struct PartsRequests {
  @Consume('nav') nav: NavPathStack;
  @State scope: string = 'open';
  @State rows: PartsRequestRow[] = [];
  @State error: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.rows = (await api<PartsRequestList>('GET', `/api/admin/workspace/parts-requests?scope=${this.scope}`)).requests;
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          ChipRow({ options: SCOPES, selected: this.scope, onSelect: (id: string) => {
            this.scope = id;
            this.load();
          } })
          errorLine(this.error)
          if (this.rows.length === 0) {
            caption('Заявок нет')
          }
          ForEach(this.rows, (row: PartsRequestRow) => {
            Column() {
              Card({ live: row.status === 'submitted' }) {
                Row() {
                  Text(`№${row.id} · ${row.customer.name ?? 'Клиент'}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.copy')).layoutWeight(1)
                  Text(STATUS_LABELS.get(row.status) ?? row.status).fontSize(CAPTION_SIZE).fontColor(toneText('info'))
                }
                .width('100%')
                caption(`${row.vehicle.label ?? 'Автомобиль'}${row.vehicle.plate !== null ? ` · ${row.vehicle.plate}` : ''}` +
                  `${row.worker.name !== null ? ` · ${row.worker.name}` : ''}`)
                caption(`${row.lineNames.join(', ')}`)
                caption(`Позиций ${row.lineCount} · с артикулом ${row.withArticle}${row.activeSearches > 0 ?
                  ` · ищется ${row.activeSearches}` : ''} · ${formatDateTime(row.publishedAt)}`)
              }
            }
            .onClick(() => this.nav.pushPath({ name: 'PartsRequest', param: row.id }))
          }, (row: PartsRequestRow) => `${row.id}:${row.revision}:${row.status}`)
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
        .width('100%')
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title('Подбор запчастей')
    .backgroundColor($r('app.color.ground'))
    .onShown(() => this.load())
  }
}

@Component
export struct PartsRequestPage {
  requestId: number = 0;
  @State detail: PartsRequestDetail | null = null;
  @State articles: Map<number, string> = new Map<number, string>();
  @State busy: boolean = false;
  @State error: string = '';
  private timer: number = -1;

  aboutToAppear(): void {
    this.load();
    this.timer = setInterval(() => {
      if ((this.detail?.summary.activeSearches ?? 0) > 0) {
        this.load();
      }
    }, POLL_MS);
  }

  aboutToDisappear(): void {
    clearInterval(this.timer);
  }

  async load(): Promise<void> {
    try {
      this.detail = await api<PartsRequestDetail>('GET', `/api/admin/workspace/parts-requests/${this.requestId}`);
      this.error = '';
    } catch (e) {
      this.error = errorText(e);
    }
  }

  act(body: Record<string, Object>): void {
    this.busy = true;
    body['submissionKey'] = submissionKey();
    api<RequestActionReply>('POST', `/api/admin/workspace/parts-requests/${this.requestId}`, body).then(
      (reply: RequestActionReply) => {
        this.detail = reply.detail;
        this.error = '';
      }).catch((e: Object) => {
      this.error = errorText(e);
    }).finally(() => {
      this.busy = false;
    });
  }

  saveArticle(line: RequestDetailLine): void {
    const entry: Record<string, Object> = { 'lineId': line.id, 'article': this.articles.get(line.id) ?? '' };
    this.act({ 'action': 'save_articles', 'entries': [entry] });
  }

  @Builder
  candidate(line: RequestDetailLine, option: SearchCandidate) {
    Column({ space: 2 }) {
      Row() {
        Text(`${option.brand} ${option.article}`).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.copy')).layoutWeight(1)
        Text(option.vendorPrice !== null ? formatMoney(option.vendorPrice) : '—').fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.copy'))
      }
      .width('100%')
      caption(`${option.name} · ${vendorLabel(option.source)} · ${VERDICT_LABELS.get(option.verdict) ?? option.verdict}` +
        `${option.availability !== null ? ` · ${option.availability} шт` : ''}`)
      Text('Взять этот артикул ›').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => {
        this.act({ 'action': 'use_candidate', 'lineId': line.id, 'candidateId': option.id, 'replace': line.article !== null });
      })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  lineCard(line: RequestDetailLine) {
    Card() {
      Text(`${line.name}${line.quantity !== null ? ` × ${line.quantity}` : ''}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      if (line.placement !== null || line.notes !== null) {
        caption([line.placement ?? '', line.notes ?? ''].filter((part: string) => part !== '').join(' · '))
      }
      if (line.article !== null) {
        caption(`Артикул: ${line.article}${line.articleBrand !== null ? ` · ${line.articleBrand}` : ''}`)
      }
      Row({ space: GAP }) {
        TextInput({ placeholder: 'Артикул вручную', text: this.articles.get(line.id) ?? (line.article ?? '') }).layoutWeight(1)
          .onChange((value: string) => {
            this.articles.set(line.id, value);
          })
        Text('Сохранить').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.saveArticle(line))
      }
      .width('100%')
      Row({ space: GAP }) {
        Checkbox().select(line.inBasket).onChange((checked: boolean) => {
          this.act({ 'action': 'basket', 'op': checked ? 'add' : 'remove', 'lineIds': [line.id] });
        })
        caption('В подбор')
        if (line.job !== null) {
          Text(JOB_LABELS.get(line.job.status) ?? line.job.status).fontSize(CAPTION_SIZE)
            .fontColor(line.job.status === 'error' ? toneText('danger') : toneText('info'))
          if (line.job.status === 'error' || line.job.status === 'not_found') {
            Text('Повторить').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
              .onClick(() => this.act({ 'action': 'retry_job', 'jobId': line.job?.id ?? 0 }))
          }
        }
        if (line.activeJob !== null) {
          Text('Отменить').fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
            .onClick(() => this.act({ 'action': 'cancel_job', 'jobId': line.activeJob?.id ?? 0 }))
        }
      }
      if (line.job !== null && line.job.error !== null) {
        Text(line.job.error).fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
      }
      if (line.result !== null) {
        if (line.result.stale) {
          Text('Результат устарел — позиция или автомобиль изменились').fontSize(CAPTION_SIZE).fontColor(toneText('warning'))
        }
        ForEach(line.result.candidates, (option: SearchCandidate) => {
          this.candidate(line, option)
        }, (option: SearchCandidate) => `${option.id}`)
      }
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          errorLine(this.error)
          if (this.detail !== null) {
            Text(`${this.detail.request.customer.name ?? 'Клиент'} · ${this.detail.request.vehicle.label ?? ''}`)
              .fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            caption(`${this.detail.request.vehicle.vin ?? 'VIN не указан'} · ${STATUS_LABELS.get(this.detail.request.status) ??
              this.detail.request.status}`)
            Row({ space: GAP }) {
              metric(`${this.detail.summary.lines}`, 'Позиций')
              metric(`${this.detail.summary.withArticle}`, 'С артикулом')
              metric(`${this.detail.summary.activeSearches}`, 'Ищется')
            }
            Row({ space: GAP }) {
              AppButton({ label: `Искать (${this.detail.summary.inBasket})`, loading: this.busy,
                ready: this.detail.summary.inBasket > 0, action: () => this.act({ 'action': 'start_search' }) }).layoutWeight(1)
              AppButton({ label: 'Все без артикула', secondary: true, action: () => this.act({ 'action': 'basket',
                'op': 'add_unresolved', 'lineIds': [] }) }).layoutWeight(1)
            }
            ForEach(this.detail.lines.filter((line: RequestDetailLine) => !line.removed), (line: RequestDetailLine) => {
              this.lineCard(line)
            }, (line: RequestDetailLine) => `${line.id}:${line.article ?? ''}:${line.inBasket}:${line.job?.status ?? ''}:` +
              `${line.result?.candidates.length ?? 0}`)
            sectionTitle('Статус заявки')
            Row({ space: GAP }) {
              AppButton({ label: 'Подобрано', secondary: true, action: () => this.act({ 'action': 'set_status', 'status': 'resolved' }) })
                .layoutWeight(1)
              AppButton({ label: 'Отменить', secondary: true, action: () => this.act({ 'action': 'set_status', 'status': 'cancelled' }) })
                .layoutWeight(1)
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
    .title(`Заявка №${this.requestId}`)
    .backgroundColor($r('app.color.ground'))
  }
}
