import { promptAction } from '@kit.ArkUI';
import { api } from '../../core/ApiClient';
import { errorText, submissionKey } from '../../core/AdminApi';
import { formatDateTime } from '../../core/Format';
import { CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING } from '../../core/Theme';
import { caption, errorLine, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';

const SMS_PROVIDER_LABELS: Map<string, string> = new Map<string, string>([
  ['engagelab', 'EngageLab'], ['twilio', 'Twilio'], ['console', 'консоль (разработка)']
]);

interface StoredSettings {
  ownerNotifyPhone: string | null;
  ownerNotifyEmail: string | null;
  smsWithMessenger: boolean;
  contactPartsPhone: string | null;
  contactAppPhone: string | null;
  contactEmail: string | null;
  workHours: string | null;
  instagramHandle: string | null;
  shopAddress: string | null;
  updatedAt: string | null;
}

interface SmsStatus {
  provider: string;
  configured: boolean;
  notifications: boolean;
}

interface SettingsPayload {
  settings: StoredSettings;
  sms: SmsStatus;
  adminLoginPhones: string[];
}

interface SettingsBody {
  submissionKey: string;
  ownerNotifyPhone: string;
  ownerNotifyEmail: string;
  smsWithMessenger: boolean;
  contactPartsPhone: string;
  contactAppPhone: string;
  contactEmail: string;
  workHours: string;
  instagramHandle: string;
  shopAddress: string;
}

function smsLine(sms: SmsStatus | null): string {
  if (sms === null || sms.provider === '') {
    return 'SMS-провайдер не настроен — сообщения отправляться не будут.';
  }
  const name = SMS_PROVIDER_LABELS.get(sms.provider) ?? sms.provider;
  if (!sms.notifications) {
    return `SMS-провайдер: ${name}. Уведомления не настроены (для EngageLab нужен шаблон ENGAGELAB_NOTIFY_TEMPLATE_ID) — ` +
      'отправляться будут только коды входа.';
  }
  return `SMS-провайдер: ${name}.`;
}

@Component
export struct AdminShopSettings {
  @State loaded: boolean = false;
  @State ownerNotifyPhone: string = '';
  @State ownerNotifyEmail: string = '';
  @State smsWithMessenger: boolean = false;
  @State contactPartsPhone: string = '';
  @State contactAppPhone: string = '';
  @State contactEmail: string = '';
  @State workHours: string = '';
  @State instagramHandle: string = '';
  @State shopAddress: string = '';
  @State sms: SmsStatus | null = null;
  @State adminPhones: string[] = [];
  @State savedAt: string = '';
  @State error: string = '';
  @State busy: boolean = false;
  submission: string = submissionKey();

  aboutToAppear(): void {
    this.load();
  }

  apply(payload: SettingsPayload): void {
    const stored = payload.settings;
    this.ownerNotifyPhone = stored.ownerNotifyPhone ?? '';
    this.ownerNotifyEmail = stored.ownerNotifyEmail ?? '';
    this.smsWithMessenger = stored.smsWithMessenger;
    this.contactPartsPhone = stored.contactPartsPhone ?? '';
    this.contactAppPhone = stored.contactAppPhone ?? '';
    this.contactEmail = stored.contactEmail ?? '';
    this.workHours = stored.workHours ?? '';
    this.instagramHandle = stored.instagramHandle ?? '';
    this.shopAddress = stored.shopAddress ?? '';
    this.savedAt = stored.updatedAt ?? '';
    this.sms = payload.sms;
    this.adminPhones = payload.adminLoginPhones;
    this.loaded = true;
  }

  async load(): Promise<void> {
    try {
      this.apply(await api<SettingsPayload>('GET', '/api/admin/workspace/settings'));
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async save(): Promise<void> {
    this.busy = true;
    this.error = '';
    try {
      const body: SettingsBody = { submissionKey: this.submission, ownerNotifyPhone: this.ownerNotifyPhone.trim(),
        ownerNotifyEmail: this.ownerNotifyEmail.trim(), smsWithMessenger: this.smsWithMessenger,
        contactPartsPhone: this.contactPartsPhone.trim(), contactAppPhone: this.contactAppPhone.trim(),
        contactEmail: this.contactEmail.trim(), workHours: this.workHours.trim(), instagramHandle: this.instagramHandle.trim(),
        shopAddress: this.shopAddress.trim() };
      this.apply(await api<SettingsPayload>('PATCH', '/api/admin/workspace/settings', body as Object as Record<string, Object>));
      promptAction.showToast({ message: 'Сохранено' });
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.submission = submissionKey();
      this.busy = false;
    }
  }

  @Builder
  input(label: string, hint: string, value: string, type: InputType, change: (value: string) => void) {
    Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    TextInput({ text: value }).type(type).height(CONTROL_HEIGHT).borderRadius(CONTROL_RADIUS).onChange(change)
    caption(hint)
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.loaded) {
            Card() {
              sectionTitle('SMS-уведомления')
              this.input('Телефон для уведомлений о заказах',
                'Сюда приходит SMS, когда клиент оформляет заказ. Оставьте пустым, чтобы не получать.', this.ownerNotifyPhone,
                InputType.PhoneNumber, (value: string) => {
                  this.ownerNotifyPhone = value;
                })
              this.input('E-mail для уведомлений', 'Сохраняется для уведомлений по почте; письма пока не отправляются.',
                this.ownerNotifyEmail, InputType.Email, (value: string) => {
                  this.ownerNotifyEmail = value;
                })
              Row({ space: GAP }) {
                Text('Дублировать уведомления по SMS клиентам с Telegram').fontSize(CAPTION_SIZE).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.smsWithMessenger }).onChange((isOn: boolean) => {
                  this.smsWithMessenger = isOn;
                })
              }
              .width('100%')
              caption(this.smsWithMessenger
                ? 'Клиент с Telegram получит уведомление и в Telegram, и по SMS — каждое SMS платное.'
                : 'Клиент с Telegram получает уведомления только в Telegram; SMS уходит тем, у кого Telegram нет.')
              caption(smsLine(this.sms))
              caption(`Номер администратора (вход): ${this.adminPhones.length > 0 ? this.adminPhones.join(', ') : 'не задан'}. ` +
                'Меняется только в настройках сервера (ADMIN_PHONES).')
            }
            Card() {
              sectionTitle('Контакты магазина')
              this.input('Телефон «Подбор запчастей»', 'WhatsApp и звонок. Пусто — номер по умолчанию.', this.contactPartsPhone,
                InputType.PhoneNumber, (value: string) => {
                  this.contactPartsPhone = value;
                })
              this.input('Телефон «Помощь по приложению»', 'WhatsApp и звонок. Пусто — номер по умолчанию.',
                this.contactAppPhone, InputType.PhoneNumber, (value: string) => {
                  this.contactAppPhone = value;
                })
              this.input('E-mail магазина', 'Пусто — e-mail в приложении не показывается.', this.contactEmail, InputType.Email,
                (value: string) => {
                  this.contactEmail = value;
                })
              this.input('Часы работы', 'До 80 символов, например «Пн–Сб 9:00–19:00».', this.workHours, InputType.Normal,
                (value: string) => {
                  this.workHours = value;
                })
              this.input('Instagram', 'Имя аккаунта или ссылка на него.', this.instagramHandle, InputType.Normal,
                (value: string) => {
                  this.instagramHandle = value;
                })
              this.input('Адрес', 'Пусто — не показывается.', this.shopAddress, InputType.Normal, (value: string) => {
                this.shopAddress = value;
              })
            }
            if (this.savedAt !== '') {
              caption(`Последнее изменение: ${formatDateTime(this.savedAt)}`)
            }
            errorLine(this.error)
            AppButton({ label: 'Сохранить', loading: this.busy, action: () => this.save() })
          } else {
            errorLine(this.error)
            LoadingProgress().width(32).height(32)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
    }
    .title('Настройки магазина')
    .backgroundColor($r('app.color.ground'))
  }
}
