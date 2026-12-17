import { api, ApiError, SendCodeResult, signOut } from '../../core/ApiClient';
import { NotificationList, NotificationPreferences, PreferencesResult, Profile, ProfileResult } from '../../core/Models';
import { CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, KICKER_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';

const NAME_MIN = 2;
const NAME_MAX = 80;
const CODE_DIGITS = 6;
const CHANNEL_NAMES: Record<string, string> = { 'email': 'почту', 'phone': 'телефон' };

interface NoticeChannel {
  key: string;
  title: string;
  hint: string;
}

const NOTICE_CHANNELS: NoticeChannel[] = [
  { key: 'website', title: 'В личном кабинете', hint: 'Показывать уведомления на колокольчике в шапке.' },
  { key: 'messengers', title: 'Telegram и мессенджеры', hint: 'Присылать статусы в чат, где вы общаетесь с сервисом.' },
  { key: 'sms', title: 'SMS и e-mail',
    hint: 'Присылать статусы так же, как код для входа. Работает, если мессенджер не подключён.' }
];

@Component
export struct ProfileSheet {
  @StorageLink('userName') userName: string = '';
  @State firstName: string = '';
  @State lastName: string = '';
  @State city: string = '';
  @State email: string = '';
  @State phone: string = '';
  @State unverified: string[] = [];
  @State codeChannel: string = '';
  @State code: string = '';
  @State message: string = '';
  @State busy: boolean = false;
  @State channels: NotificationPreferences = { website: true, messengers: true, sms: true };
  linked: () => void = () => {
  };

  aboutToAppear(): void {
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      this.fill((await api<ProfileResult>('GET', '/api/account/profile')).user);
    } catch (e) {
      this.message = (e as ApiError).message;
    }
    try {
      this.channels = (await api<NotificationList>('GET', '/api/account/notifications')).preferences ?? this.channels;
    } catch (e) {
      this.channels = { website: true, messengers: true, sms: true };
    }
  }

  fill(user: Profile): void {
    const parts = user.name.split(' ');
    this.firstName = parts[0];
    this.lastName = parts.slice(1).join(' ');
    this.city = user.city;
    this.email = user.email ?? '';
    this.phone = user.phone ?? '';
    this.userName = user.name;
    const pending: string[] = [];
    if (user.email !== null && !user.email_verified) {
      pending.push('email');
    }
    if (user.phone !== null && !user.phone_verified) {
      pending.push('phone');
    }
    this.unverified = pending;
  }

  async save(): Promise<void> {
    const name = `${this.firstName.trim()} ${this.lastName.trim()}`.trim();
    if (name.length < NAME_MIN || name.length > NAME_MAX) {
      this.message = `Введите имя длиной от ${NAME_MIN} до ${NAME_MAX} символов.`;
      return;
    }
    this.busy = true;
    try {
      const result = await api<ProfileResult>('PATCH', '/api/account/profile', {
        'name': name, 'email': this.email.trim(), 'phone': this.phone.trim(), 'city': this.city.trim()
      });
      this.fill(result.user);
      this.codeChannel = '';
      this.message = this.unverified.length > 0 ?
        `Профиль сохранён. Подтвердите ${this.unverified.map((c: string) => CHANNEL_NAMES[c]).join(' и ')}, ` +
          'чтобы завершить изменение.' : 'Профиль сохранён.';
    } catch (e) {
      this.message = (e as ApiError).message;
    } finally {
      this.busy = false;
    }
  }

  async sendCode(channel: string): Promise<void> {
    this.busy = true;
    try {
      const result = await api<SendCodeResult>('POST', '/api/auth/send-code', {
        'channel': channel, 'identifier': channel === 'email' ? this.email.trim() : this.phone.trim()
      });
      this.codeChannel = channel;
      this.code = '';
      this.message = `Код отправлен на ${result.sent_to}.`;
    } catch (e) {
      this.message = (e as ApiError).message;
    } finally {
      this.busy = false;
    }
  }

  async confirm(): Promise<void> {
    this.busy = true;
    try {
      const result = await api<ProfileResult>('POST', '/api/account/verify-contact', {
        'channel': this.codeChannel, 'code': this.code,
        'identifier': this.codeChannel === 'email' ? this.email.trim() : this.phone.trim()
      });
      this.fill(result.user);
      this.codeChannel = '';
      this.message = result.merged ? 'Телефон подтверждён. История из Telegram подключена к аккаунту.' :
        'Контакт подтверждён.';
      if (result.merged) {
        this.linked();
      }
    } catch (e) {
      this.message = (e as ApiError).message;
    } finally {
      this.busy = false;
    }
  }

  channelOn(key: string): boolean {
    return key === 'website' ? this.channels.website : key === 'messengers' ? this.channels.messengers : this.channels.sms;
  }

  async toggleChannel(key: string, on: boolean): Promise<void> {
    const patch: Record<string, Object> = {};
    patch[key] = on;
    try {
      this.channels = (await api<PreferencesResult>('PATCH', '/api/account/notifications', patch)).preferences;
    } catch (e) {
      this.message = (e as ApiError).message;
    }
  }

  @Builder
  label(text: string) {
    Text(text).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).width('100%')
  }

  build() {
    Scroll() {
      Column({ space: GAP }) {
        Text('Мой профиль').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
        Text('Личные данные').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text('Контактные данные привязаны к подтверждённому аккаунту.')
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        this.label('Имя')
        TextInput({ text: this.firstName, placeholder: '' }).type(InputType.Normal).height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS).enabled(!this.busy).onChange((v: string) => this.firstName = v)
        this.label('Фамилия')
        TextInput({ text: this.lastName, placeholder: '' }).type(InputType.Normal).height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS).enabled(!this.busy).onChange((v: string) => this.lastName = v)
        this.label('Город')
        TextInput({ text: this.city, placeholder: 'Например, Астана' }).type(InputType.Normal).height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS).enabled(!this.busy).onChange((v: string) => this.city = v)
        this.label('Электронная почта')
        TextInput({ text: this.email, placeholder: 'you@example.com' }).type(InputType.Email).height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS).enabled(!this.busy).onChange((v: string) => this.email = v)
        this.label('Подтверждённый телефон')
        TextInput({ text: this.phone, placeholder: '+7 777 123 45 67' }).type(InputType.PhoneNumber).height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS).enabled(!this.busy).onChange((v: string) => this.phone = v)
        if (this.message !== '') {
          Text(this.message).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft')).width('100%')
        }
        AppButton({ label: this.busy ? 'Сохраняем…' : 'Сохранить профиль', loading: this.busy,
          action: () => this.save() })
        ForEach(this.unverified, (channel: string) => {
          if (this.codeChannel !== channel) {
            AppButton({ label: `Подтвердить ${CHANNEL_NAMES[channel]}`, secondary: true, ready: !this.busy,
              action: () => this.sendCode(channel) })
          }
        }, (channel: string) => channel)
        if (this.codeChannel !== '') {
          this.label('Код из сообщения')
          TextInput({ text: this.code, placeholder: '••••••' }).type(InputType.Number).height(CONTROL_HEIGHT)
            .borderRadius(CONTROL_RADIUS).enabled(!this.busy).onChange((v: string) => this.code = v)
          AppButton({ label: 'Подтвердить', ready: this.code.length === CODE_DIGITS && !this.busy,
            action: () => this.confirm() })
        }
        Text('Уведомления').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text('Каждый канал включается отдельно. Настройки сохраняются в аккаунте и действуют на всех устройствах.')
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        ForEach(NOTICE_CHANNELS, (channel: NoticeChannel) => {
          Row({ space: GAP }) {
            Column() {
              Text(channel.title).fontColor($r('app.color.copy')).fontWeight(FontWeight.Medium)
              Text(channel.hint).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.channelOn(channel.key) })
              .onChange((on: boolean) => this.toggleChannel(channel.key, on))
          }
          .width('100%')
        }, (channel: NoticeChannel) => channel.key)
        AppButton({ label: 'Выйти из аккаунта', secondary: true, action: () => signOut() })
      }
      .alignItems(HorizontalAlign.Start)
      .padding(GAP * 2)
    }
    .height('100%')
    .align(Alignment.Top)
  }
}
