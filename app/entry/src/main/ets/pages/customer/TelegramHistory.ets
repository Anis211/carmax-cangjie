import { t } from '../../core/I18n';
import { common } from '@kit.AbilityKit';
import { api, ApiError } from '../../core/ApiClient';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING, PANEL_RADIUS } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';

const PAGE = 40;
const STATUS_PATH = '/api/account/telegram';
const MESSAGES_PATH = '/api/account/telegram/messages';
const ATTACHMENT_LABELS: Record<string, string> = {
  'photo': t('📷 Фото'), 'voice': t('🎤 Голосовое сообщение'), 'audio': t('🎵 Аудио'), 'video': t('🎬 Видео')
};

interface TelegramStatus {
  configured: boolean;
  status: string;
  name?: string;
  unread?: number;
}

interface TelegramLink {
  url: string;
  expiresAt: string;
}

interface TelegramAttachment {
  kind: string;
  label?: string;
  fileName?: string;
}

interface TelegramMessage {
  id: number;
  role: string;
  type: string;
  text: string;
  attachment: TelegramAttachment | null;
  buttons: string[];
  status: string | null;
  sentAt: string;
  editedAt: string | null;
}

interface TelegramPage {
  messages: TelegramMessage[];
  hasMoreBefore: boolean;
  backfilledCount?: number;
}

function clock(value: string): string {
  const date = new Date(value);
  return `${date.getHours().toString().padStart(2, '0')}:${date.getMinutes().toString().padStart(2, '0')}`;
}

function attachmentLabel(attachment: TelegramAttachment): string {
  return attachment.fileName ?? ATTACHMENT_LABELS[attachment.kind] ?? attachment.label ?? t('📎 Вложение');
}

@Component
export struct TelegramHistory {
  @State state: string = 'loading';
  @State name: string = '';
  @State messages: TelegramMessage[] = [];
  @State hasMoreBefore: boolean = false;
  @State backfilled: number = 0;
  @State link: string = '';
  @State error: string = '';
  @State busy: boolean = false;
  @State confirming: boolean = false;
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.loadStatus();
  }

  async loadStatus(): Promise<void> {
    try {
      const status = await api<TelegramStatus>('GET', STATUS_PATH);
      if (!status.configured) {
        this.state = 'unconfigured';
      } else if (status.status === 'linked') {
        this.name = status.name ?? '';
        this.link = '';
        this.state = 'linked';
        await this.loadLatest();
      } else {
        this.messages = [];
        this.state = 'not_linked';
      }
    } catch (e) {
      this.state = this.state === 'loading' ? 'error' : this.state;
    }
  }

  async loadLatest(): Promise<void> {
    try {
      const page = await api<TelegramPage>('GET', `${MESSAGES_PATH}?limit=${PAGE}`);
      this.messages = page.messages;
      this.hasMoreBefore = page.hasMoreBefore;
      this.backfilled = page.backfilledCount ?? 0;
      this.scroller.scrollEdge(Edge.Bottom);
      await this.markRead();
    } catch (e) {
      this.error = (e as ApiError).message;
    }
  }

  async loadOlder(): Promise<void> {
    if (this.messages.length === 0) {
      return;
    }
    try {
      const page = await api<TelegramPage>('GET', `${MESSAGES_PATH}?before=${this.messages[0].id}&limit=${PAGE}`);
      this.messages = page.messages.concat(this.messages);
      this.hasMoreBefore = page.hasMoreBefore;
    } catch (e) {
      this.error = (e as ApiError).message;
    }
  }

  async markRead(): Promise<void> {
    if (this.messages.length === 0) {
      return;
    }
    try {
      await api<Object>('POST', MESSAGES_PATH, { 'readUpTo': this.messages[this.messages.length - 1].id });
    } catch (e) {
      this.error = '';
    }
  }

  async connect(): Promise<void> {
    this.busy = true;
    this.error = '';
    try {
      const created = await api<TelegramLink>('POST', STATUS_PATH);
      this.link = created.url;
      this.open();
    } catch (e) {
      const failure = e as ApiError;
      if (failure.data['code'] === 'already_linked') {
        await this.loadStatus();
      } else {
        this.error = failure.message || t('Не удалось создать ссылку. Попробуйте ещё раз.');
      }
    } finally {
      this.busy = false;
    }
  }

  open(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.openLink(this.link).catch(() => {
      this.error = t('Не удалось открыть Telegram. Скопируйте ссылку вручную.');
    });
  }

  async disconnect(): Promise<void> {
    this.busy = true;
    this.error = '';
    try {
      await api<Object>('DELETE', STATUS_PATH);
      this.messages = [];
      this.confirming = false;
      this.state = 'not_linked';
    } catch (e) {
      this.error = t('Не удалось отключить Telegram. Попробуйте ещё раз.');
    } finally {
      this.busy = false;
    }
  }

  @Builder
  notice(text: string) {
    Text(text).fontSize(BODY_SIZE).fontColor($r('app.color.copy_soft')).textAlign(TextAlign.Center).width('100%')
  }

  @Builder
  bubble(message: TelegramMessage) {
    Row() {
      Column({ space: 4 }) {
        if (message.attachment !== null) {
          Text(attachmentLabel(message.attachment)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        if (message.text !== '') {
          Text(message.text).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        } else if (message.attachment === null && message.type === 'unsupported') {
          Text(t('Сообщение этого типа здесь не отображается')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        ForEach(message.buttons, (label: string) => {
          Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
        }, (label: string, index: number) => `${index}-${label}`)
        Text(`${clock(message.sentAt)}${message.editedAt !== null ? t(' · изменено') : ''}` +
          `${message.status === 'failed' ? t(' · не доставлено') : ''}`)
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start)
      .padding(GAP)
      .borderRadius(PANEL_RADIUS)
      .backgroundColor(message.role === 'customer' ? $r('app.color.accent_wash') : $r('app.color.panel'))
      .constraintSize({ maxWidth: '85%' })
    }
    .width('100%')
    .justifyContent(message.role === 'customer' ? FlexAlign.End : FlexAlign.Start)
  }

  build() {
    NavDestination() {
      Column({ space: GAP }) {
        if (this.state === 'loading') {
          this.notice(t('Проверяем подключение Telegram…'))
        } else if (this.state === 'error') {
          this.notice(t('Не удалось проверить подключение Telegram.'))
          AppButton({ label: t('Повторить'), secondary: true, action: () => this.loadStatus() })
        } else if (this.state === 'unconfigured') {
          this.notice(t('Telegram сейчас недоступен: интеграция не настроена на сервере.'))
        } else if (this.state === 'not_linked') {
          this.notice(t('Подключите Telegram, чтобы видеть вашу переписку с Maxibot.'))
          if (this.link !== '') {
            AppButton({ label: t('Открыть Telegram'), action: () => this.open() })
            Text(t('Нажмите «Подключить» в чате с ботом. Ссылка одноразовая и действует 10 минут. Затем вернитесь сюда.'))
              .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            AppButton({ label: t('Я подключил'), secondary: true, action: () => this.loadStatus() })
          } else {
            AppButton({ label: this.busy ? t('Создаём ссылку…') : t('Подключить Telegram'), loading: this.busy,
              action: () => this.connect() })
          }
        } else {
          Text(t('Telegram подключён{0}. Переписка синхронизируется.', this.name !== '' ? ` (${this.name})` : ''))
            .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft')).width('100%')
          if (this.confirming) {
            Text(t('Переписка в приложении не пострадает, а история в Telegram останется в Telegram. Здесь она перестанет отображаться.')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            Row({ space: GAP }) {
              AppButton({ label: t('Отключить'), ready: !this.busy, action: () => this.disconnect() })
              AppButton({ label: t('Отмена'), secondary: true, action: () => this.confirming = false })
            }
          } else {
            AppButton({ label: t('Отключить Telegram'), secondary: true, action: () => this.confirming = true })
          }
          List({ space: GAP, scroller: this.scroller }) {
            if (this.hasMoreBefore) {
              ListItem() {
                AppButton({ label: t('Показать более ранние сообщения'), secondary: true, action: () => this.loadOlder() })
              }
            } else if (this.backfilled > 0) {
              ListItem() {
                Text(t('Начало переписки перенесено из сохранённой истории Maxibot: фото и вложения тех сообщений не сохранились, а несколько подряд отправленных сообщений могли быть объединены в одно.'))
                  .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              }
            }
            ForEach(this.messages, (message: TelegramMessage) => {
              ListItem() {
                this.bubble(message)
              }
            }, (message: TelegramMessage) => `${message.id}`)
          }
          .layoutWeight(1)
          .onReachEnd(() => this.markRead())
        }
        if (this.error !== '') {
          Text(this.error).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
        }
      }
      .padding(PAGE_PADDING)
      .height('100%')
      .backgroundColor($r('app.color.ground'))
    }
    .title('Telegram')
  }
}
