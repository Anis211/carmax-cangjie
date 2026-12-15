import { ItemRestriction, SegmentButton, SegmentButtonOptions, SegmentButtonTextItem } from '@kit.ArkUI';
import { api, ApiError, enter, SendCodeResult, VerifyResult } from '../core/ApiClient';
import { AppButton } from '../components/AppButton';
import {
  BODY_SIZE, CAPTION_SIZE, CODE_LETTER_SPACING, CODE_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING,
  PANEL_RADIUS, TITLE_SIZE
} from '../core/Theme';

const RESEND_SECONDS = 60;
const CODE_LENGTH = 6;
const PHONE_DIGITS = 10;
const EMAIL_SHAPE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const NAME_MIN_LENGTH = 2;
const PASSWORD_MIN_LENGTH = 8;
const SUCCESS_DELAY_MS = 900;
const SIGN_IN = 0;
const SIGN_UP = 1;
const BY_PHONE = 0;
const BY_EMAIL = 1;

@Component
export struct SignIn {
  @Consume('nav') nav: NavPathStack;
  @StorageProp('serverUrl') serverUrl: string = '';
  @StorageProp('mockApi') mockApi: boolean = false;
  @State modes: SegmentButtonOptions = SegmentButtonOptions.tab({
    buttons: [{ text: 'Вход' }, { text: 'Регистрация' }] as ItemRestriction<SegmentButtonTextItem>
  });
  @State mode: number[] = [SIGN_IN];
  @State channels: SegmentButtonOptions = SegmentButtonOptions.tab({
    buttons: [{ text: 'Телефон' }, { text: 'Email' }] as ItemRestriction<SegmentButtonTextItem>
  });
  @State channel: number[] = [BY_PHONE];
  @State email: string = '';
  @State step: string = 'form';
  @State name: string = '';
  @State phone: string = '';
  @State code: string = '';
  @State adminKey: string = '';
  @State loading: boolean = false;
  @State error: string = '';
  @State sentTo: string = '';
  @State resendIn: number = 0;
  @State created: boolean = false;
  @State password: string = '';
  @State passwordConfirm: string = '';
  @State codeOnly: boolean = false;
  @State passwordSetup: string = 'create';
  private timer: number = -1;

  aboutToDisappear(): void {
    clearInterval(this.timer);
  }

  signingUp(): boolean {
    return this.mode[0] === SIGN_UP;
  }

  nameOk(): boolean {
    return this.name.trim().length >= NAME_MIN_LENGTH;
  }

  byEmail(): boolean {
    return this.channel[0] === BY_EMAIL;
  }

  contact(): Record<string, Object> {
    return {
      'channel': this.byEmail() ? 'email' : 'phone',
      'identifier': this.byEmail() ? this.email.trim() : `+7${this.phone}`
    };
  }

  newPasswordOk(): boolean {
    return this.password.length >= PASSWORD_MIN_LENGTH && this.password === this.passwordConfirm;
  }

  passwordReady(): boolean {
    if (this.signingUp()) {
      return this.newPasswordOk();
    }
    return this.codeOnly || this.password.length > 0;
  }

  contactReady(): boolean {
    return this.byEmail() ? EMAIL_SHAPE.test(this.email.trim()) : this.phone.length === PHONE_DIGITS;
  }

  startCountdown(seconds: number): void {
    clearInterval(this.timer);
    this.resendIn = seconds;
    this.timer = setInterval(() => {
      this.resendIn = Math.max(0, this.resendIn - 1);
      if (this.resendIn === 0) {
        clearInterval(this.timer);
      }
    }, 1000);
  }

  async run(work: () => Promise<void>): Promise<void> {
    if (this.loading) {
      return;
    }
    this.loading = true;
    this.error = '';
    try {
      await work();
    } catch (e) {
      const failure = e as ApiError;
      const retry = failure.data?.['retry_after_seconds'];
      if (typeof retry === 'number') {
        this.startCountdown(retry);
      }
      this.error = failure.message;
    } finally {
      this.loading = false;
    }
  }

  sendCode(): void {
    this.run(async () => {
      const withPassword = !this.signingUp() && !this.codeOnly;
      const body = this.contact();
      if (withPassword) {
        body['password'] = this.password;
      }
      const result = await api<SendCodeResult>('POST', withPassword ? '/api/auth/sign-in' : '/api/auth/send-code', body);
      this.sentTo = result.sent_to;
      this.code = '';
      this.step = 'verify';
      this.startCountdown(RESEND_SECONDS);
    });
  }

  verifyCode(): void {
    this.run(async () => {
      try {
        const body = this.contact();
        body['code'] = this.code;
        body['name'] = this.name.trim();
        if ((this.signingUp() || this.step === 'password') && this.password !== '') {
          body['newPassword'] = this.password;
          body['newPasswordConfirm'] = this.passwordConfirm;
        }
        const result = await api<VerifyResult>('POST', '/api/auth/verify-code', body);
        AppStorage.setOrCreate('token', result.token);
        if (result.admin_key_required) {
          AppStorage.setOrCreate('userName', result.user.name);
          this.step = 'admin-key';
          return;
        }
        this.created = result.created;
        this.step = 'success';
        setTimeout(() => enter(result.role === 'worker' ? 'Worker' : 'Account', result.user), SUCCESS_DELAY_MS);
      } catch (e) {
        const failure = e as ApiError;
        if (failure.data?.['field'] === 'name' && failure.data?.['code_still_valid'] === true) {
          this.mode = [SIGN_UP];
          this.step = 'name';
          return;
        }
        if (failure.data?.['field'] === 'password' && failure.data?.['code_still_valid'] === true) {
          const wasAsking = this.step === 'password';
          this.passwordSetup = failure.data?.['password_setup'] === 'reset' ? 'reset' : 'create';
          this.step = 'password';
          if (wasAsking) {
            throw failure;
          }
          this.password = '';
          this.passwordConfirm = '';
          return;
        }
        if (this.step === 'verify') {
          this.code = '';
        }
        throw failure;
      }
    });
  }

  submitAdminKey(): void {
    this.run(async () => {
      await api<Object>('POST', '/api/auth/admin-key', { 'key': this.adminKey });
      this.step = 'success';
      setTimeout(() => AppStorage.setOrCreate('home', 'Admin'), SUCCESS_DELAY_MS);
    });
  }

  selectMode(): void {
    this.name = '';
    this.code = '';
    this.password = '';
    this.passwordConfirm = '';
    this.codeOnly = false;
    this.error = '';
    this.step = 'form';
  }

  @Builder
  heading(title: string, lead: string) {
    Column({ space: 6 }) {
      Text(title).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text(lead).fontSize(BODY_SIZE).fontColor($r('app.color.muted'))
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  errorLine() {
    if (this.error !== '') {
      Text(this.error)
        .fontSize(CAPTION_SIZE)
        .fontColor($r('app.color.danger_text'))
        .width('100%')
        .accessibilityText(this.error)
    }
  }

  @Builder
  field(label: string) {
    Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).width('100%')
  }

  @Builder
  nameInput() {
    this.field('Имя')
    TextInput({ text: this.name, placeholder: 'Как к вам обращаться' })
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .enabled(!this.loading)
      .onChange((value: string) => this.name = value)
  }

  @Builder
  newPasswordInputs() {
    this.field('Пароль')
    TextInput({ text: this.password, placeholder: `Не короче ${PASSWORD_MIN_LENGTH} символов` })
      .type(InputType.NEW_PASSWORD)
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .enabled(!this.loading)
      .onChange((value: string) => this.password = value)
    this.field('Повторите пароль')
    TextInput({ text: this.passwordConfirm })
      .type(InputType.NEW_PASSWORD)
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .enabled(!this.loading)
      .onChange((value: string) => this.passwordConfirm = value)
    if (this.passwordConfirm.length > 0 && this.passwordConfirm !== this.password) {
      Text('Пароли не совпадают.').fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
    }
  }

  @Builder
  form() {
    SegmentButton({
      options: this.modes,
      selectedIndexes: $mode,
      onItemClicked: () => this.selectMode()
    })
    this.heading(this.signingUp() ? 'Создать аккаунт' : 'Войти в аккаунт',
      this.signingUp() ? 'Нужны имя, контакт для кода и пароль.' : 'По номеру телефона или email.')
    SegmentButton({
      options: this.channels,
      selectedIndexes: $channel,
      onItemClicked: () => this.error = ''
    })
    if (this.signingUp()) {
      this.nameInput()
    }
    this.field(this.byEmail() ? 'Email' : 'Номер телефона')
    if (this.byEmail()) {
      TextInput({ text: this.email, placeholder: 'name@example.com' })
        .type(InputType.Email)
        .height(CONTROL_HEIGHT)
        .borderRadius(CONTROL_RADIUS)
        .enabled(!this.loading)
        .onChange((value: string) => this.email = value)
        .onSubmit(() => this.sendCode())
    } else {
      Row({ space: 8 }) {
        Text('+7').fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        TextInput({ text: this.phone, placeholder: '700 000 00 00' })
          .type(InputType.PhoneNumber)
          .maxLength(PHONE_DIGITS)
          .layoutWeight(1)
          .height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS)
          .enabled(!this.loading)
          .onChange((value: string) => this.phone = value.replace(/\D/g, ''))
          .onSubmit(() => this.sendCode())
      }
    }
    if (this.signingUp()) {
      this.newPasswordInputs()
    } else if (!this.codeOnly) {
      this.field('Пароль')
      TextInput({ text: this.password })
        .type(InputType.Password)
        .height(CONTROL_HEIGHT)
        .borderRadius(CONTROL_RADIUS)
        .enabled(!this.loading)
        .onChange((value: string) => this.password = value)
        .onSubmit(() => this.sendCode())
    }
    this.errorLine()
    AppButton({
      label: this.loading ? 'Отправляем…' : (this.signingUp() || this.codeOnly ? 'Получить код' : 'Войти'),
      loading: this.loading,
      ready: this.contactReady() && this.passwordReady() && (!this.signingUp() || this.nameOk()),
      action: () => this.sendCode()
    })
    if (!this.signingUp()) {
      Text(this.codeOnly ? 'Войти с паролем' : 'Забыли пароль? Войти по коду')
        .fontSize(CAPTION_SIZE)
        .fontColor($r('app.color.accent_text'))
        .onClick(() => {
          this.codeOnly = !this.codeOnly;
          this.password = '';
          this.error = '';
        })
    }
    Text(this.codeOnly
      ? `Код придёт ${this.byEmail() ? 'на почту' : 'по SMS'}; после него вы зададите новый пароль.`
      : `После пароля придёт код ${this.byEmail() ? 'на почту' : 'по SMS'} для подтверждения входа.`)
      .fontSize(CAPTION_SIZE)
      .fontColor($r('app.color.muted'))
  }

  @Builder
  verify() {
    Button('← Назад', { type: ButtonType.Normal })
      .backgroundColor(Color.Transparent)
      .fontColor($r('app.color.muted'))
      .height(CONTROL_HEIGHT)
      .padding(0)
      .onClick(() => {
        this.step = 'form';
        this.code = '';
        this.error = '';
      })
    this.heading('Введите код', `Мы отправили 6-значный код на ${this.sentTo}`)
    TextInput({ text: this.code, placeholder: '••••••' })
      .type(InputType.Number)
      .maxLength(CODE_LENGTH)
      .fontSize(CODE_SIZE)
      .letterSpacing(CODE_LETTER_SPACING)
      .textAlign(TextAlign.Center)
      .height(CONTROL_HEIGHT + GAP)
      .borderRadius(CONTROL_RADIUS)
      .defaultFocus(true)
      .enabled(!this.loading)
      .onChange((value: string) => {
        this.code = value.replace(/\D/g, '');
        if (this.code.length === CODE_LENGTH) {
          this.verifyCode();
        }
      })
    this.errorLine()
    AppButton({
      label: this.loading ? 'Проверяем…' : 'Подтвердить',
      loading: this.loading,
      ready: this.code.length === CODE_LENGTH,
      action: () => this.verifyCode()
    })
    if (this.resendIn > 0) {
      Text(`Не пришёл код? Повторно через ${this.resendIn} с`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    } else {
      AppButton({ label: 'Отправить снова', secondary: true, ready: !this.loading, action: () => this.sendCode() })
    }
  }

  @Builder
  askName() {
    this.heading('Последний шаг', `${this.sentTo} подтверждён. Как к вам обращаться?`)
    this.nameInput()
    this.errorLine()
    AppButton({
      label: this.loading ? 'Создаём аккаунт…' : 'Создать аккаунт',
      loading: this.loading,
      ready: this.nameOk(),
      action: () => this.verifyCode()
    })
  }

  @Builder
  askPassword() {
    this.heading(this.passwordSetup === 'reset' ? 'Новый пароль' : 'Придумайте пароль',
      this.passwordSetup === 'reset' ? `${this.sentTo} подтверждён. Задайте новый пароль для входа.` :
        'Пароль понадобится при следующем входе вместе с кодом.')
    this.newPasswordInputs()
    this.errorLine()
    AppButton({
      label: this.loading ? 'Сохраняем…' : 'Сохранить и войти',
      loading: this.loading,
      ready: this.newPasswordOk(),
      action: () => this.verifyCode()
    })
  }

  @Builder
  askAdminKey() {
    this.heading('Проверка администратора', 'Введите ключ администратора, чтобы завершить вход.')
    this.field('Ключ администратора')
    TextInput({ text: this.adminKey })
      .type(InputType.Password)
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .defaultFocus(true)
      .enabled(!this.loading)
      .onChange((value: string) => this.adminKey = value)
      .onSubmit(() => this.submitAdminKey())
    this.errorLine()
    AppButton({
      label: this.loading ? 'Проверяем…' : 'Продолжить',
      loading: this.loading,
      ready: this.adminKey.length > 0,
      action: () => this.submitAdminKey()
    })
  }

  @Builder
  success() {
    Column({ space: GAP }) {
      Text('✓')
        .fontSize(TITLE_SIZE)
        .fontColor($r('app.color.success_text'))
        .backgroundColor($r('app.color.success_wash'))
        .width(CONTROL_HEIGHT + GAP)
        .height(CONTROL_HEIGHT + GAP)
        .borderRadius(PANEL_RADIUS)
        .textAlign(TextAlign.Center)
      this.heading(this.created ? 'Аккаунт создан' : 'Вы вошли', 'Переходим в личный кабинет…')
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          Text('CARMAX').fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
          Column({ space: GAP }) {
            if (this.step === 'form') {
              this.form()
            } else if (this.step === 'verify') {
              this.verify()
            } else if (this.step === 'name') {
              this.askName()
            } else if (this.step === 'password') {
              this.askPassword()
            } else if (this.step === 'admin-key') {
              this.askAdminKey()
            } else {
              this.success()
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding(PAGE_PADDING)
          .borderRadius(PANEL_RADIUS)
          .backgroundColor($r('app.color.panel'))
          .border({ width: 1, color: $r('app.color.line') })

          Text('Я мастер — активировать приглашение ›')
            .fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.accent_text'))
            .onClick(() => this.nav.pushPath({ name: 'WorkerActivate' }))
          Button(this.mockApi ? 'Сервер: MockApi' : `Сервер: ${this.serverUrl}`, { type: ButtonType.Normal })
            .backgroundColor(Color.Transparent)
            .fontSize(CAPTION_SIZE)
            .fontColor($r('app.color.muted'))
            .height(CONTROL_HEIGHT)
            .onClick(() => this.nav.pushPath({ name: 'ServerSettings' }))
        }
        .padding(PAGE_PADDING)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
    }
    .title(this.signingUp() ? 'Регистрация' : 'Вход')
    .backgroundColor($r('app.color.ground'))
  }
}
