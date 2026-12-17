import { t } from '../../core/I18n';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import { promptAction } from '@kit.ArkUI';
import { ApiError, postAudio } from '../../core/ApiClient';
import { CAPTION_SIZE, CONTROL_HEIGHT } from '../../core/Theme';

const MICROPHONE: Permissions = 'ohos.permission.MICROPHONE';
const TRANSCRIBE_PATH = '/api/chat/transcribe';
const AUDIO_TYPE = 'audio/mp4';
const AUDIO_BITRATE = 64000;
const AUDIO_SAMPLE_RATE = 44100;
const MAX_RECORDING_MS = 60000;
const MIN_HOLD_MS = 300;
const MIN_AUDIO_BYTES = 32;
const LOCK_DISTANCE = 72;
const CANCEL_RATIO = 0.4;
const CANCEL_MAX = 140;
const LEVEL_POLL_MS = 100;
const CLOCK_TICK_MS = 100;
const MAX_AMPLITUDE = 32767;
const ORB_GROWTH = 0.6;
const ICON_SIZE = 20;
const ORB_SIZE = 64;

export const VOICE_TOO_SHORT = t('Удерживайте кнопку, чтобы записать голосовое сообщение.');
const VOICE_EMPTY = t('Запись оказалась пустой. Попробуйте ещё раз.');
const VOICE_FAILED = t('Не удалось записать голосовое сообщение. Попробуйте ещё раз.');
const VOICE_DENIED = t('Доступ к микрофону запрещён. Разрешите его, чтобы отправлять голосовые сообщения.');
const VOICE_UNHEARD = t('Не удалось распознать голос. Попробуйте ещё раз.');

export interface VoiceTake {
  text: string;
  path: string;
}

export function formatRecordingTime(ms: number): string {
  const tenths = Math.floor(Math.max(0, ms) / 100);
  const minutes = Math.floor(tenths / 600);
  const seconds = Math.floor(tenths / 10) % 60;
  return `${minutes}:${seconds < 10 ? '0' : ''}${seconds},${tenths % 10}`;
}

export function dragOutcome(dx: number, dy: number, cancelDistance: number): string {
  const left = Math.max(0, -dx);
  const up = Math.max(0, -dy);
  if (up > left) {
    return up >= LOCK_DISTANCE ? 'lock' : '';
  }
  return left >= Math.max(1, cancelDistance) ? 'cancel' : '';
}

class VoiceRecorder {
  private recorder: media.AVRecorder | null = null;
  private file: fileIo.File | null = null;
  path: string = '';

  async start(context: common.UIAbilityContext): Promise<void> {
    this.path = `${context.cacheDir}/maxibot-voice-${Date.now()}.m4a`;
    this.file = fileIo.openSync(this.path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    this.recorder = await media.createAVRecorder();
    const profile: media.AVRecorderProfile = {
      audioBitrate: AUDIO_BITRATE, audioChannels: 1, audioCodec: media.CodecMimeType.AUDIO_AAC,
      audioSampleRate: AUDIO_SAMPLE_RATE, fileFormat: media.ContainerFormatType.CFT_MPEG_4A
    };
    const config: media.AVRecorderConfig = {
      audioSourceType: media.AudioSourceType.AUDIO_SOURCE_TYPE_MIC, profile: profile, url: `fd://${this.file.fd}`
    };
    await this.recorder.prepare(config);
    await this.recorder.start();
  }

  async level(): Promise<number> {
    if (this.recorder === null) {
      return 0;
    }
    try {
      return Math.min(1, (await this.recorder.getAudioCapturerMaxAmplitude()) / MAX_AMPLITUDE);
    } catch (e) {
      return 0;
    }
  }

  async stop(): Promise<void> {
    const recorder = this.recorder;
    this.recorder = null;
    try {
      if (recorder !== null) {
        await recorder.stop();
        await recorder.release();
      }
    } finally {
      if (this.file !== null) {
        fileIo.closeSync(this.file);
        this.file = null;
      }
    }
  }

  bytes(): ArrayBuffer {
    const file = fileIo.openSync(this.path, fileIo.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(fileIo.statSync(this.path).size);
      fileIo.readSync(file.fd, buffer);
      return buffer;
    } finally {
      fileIo.closeSync(file);
    }
  }

  discard(): void {
    try {
      fileIo.unlinkSync(this.path);
    } catch (e) {
    }
  }
}

@Component
export struct MaxibotVoiceButton {
  @Prop disabled: boolean = false;
  @Link processing: boolean;
  onTake: (take: VoiceTake) => void = () => {};
  onError: (message: string) => void = () => {};
  @Link recording: boolean;
  @State locked: boolean = false;
  @State elapsed: number = 0;
  @State level: number = 0;
  @State drag: string = '';
  private recorder: VoiceRecorder | null = null;
  private pressedAt: number = 0;
  private startX: number = 0;
  private startY: number = 0;
  private rowWidth: number = 0;
  private starting: boolean = false;
  private released: boolean = false;
  private clockTimer: number = -1;
  private levelTimer: number = -1;
  private limitTimer: number = -1;

  aboutToDisappear(): void {
    this.finish(true);
  }

  async microphoneAllowed(context: common.UIAbilityContext): Promise<boolean> {
    const manager = abilityAccessCtrl.createAtManager();
    const result = await manager.requestPermissionsFromUser(context, [MICROPHONE]);
    return result.authResults.length > 0 && result.authResults[0] === 0;
  }

  async begin(): Promise<void> {
    if (this.disabled || this.processing || this.recording || this.starting) {
      return;
    }
    this.starting = true;
    this.released = false;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      if (!(await this.microphoneAllowed(context))) {
        this.onError(VOICE_DENIED);
        return;
      }
      if (this.released) {
        return;
      }
      const recorder = new VoiceRecorder();
      await recorder.start(context);
      this.recorder = recorder;
      this.recording = true;
      this.elapsed = 0;
      const startedAt = Date.now();
      this.clockTimer = setInterval(() => {
        this.elapsed = Date.now() - startedAt;
      }, CLOCK_TICK_MS);
      this.levelTimer = setInterval(async () => {
        this.level = await recorder.level();
      }, LEVEL_POLL_MS);
      this.limitTimer = setTimeout(() => this.finish(false), MAX_RECORDING_MS);
      if (this.released && !this.locked) {
        this.finish(Date.now() - this.pressedAt < MIN_HOLD_MS);
      }
    } catch (e) {
      this.recorder?.discard();
      this.recorder = null;
      this.recording = false;
      this.onError(VOICE_FAILED);
    } finally {
      this.starting = false;
    }
  }

  async finish(discard: boolean): Promise<void> {
    clearInterval(this.clockTimer);
    clearInterval(this.levelTimer);
    clearTimeout(this.limitTimer);
    const recorder = this.recorder;
    this.recorder = null;
    this.recording = false;
    this.locked = false;
    this.drag = '';
    this.level = 0;
    if (recorder === null) {
      return;
    }
    try {
      await recorder.stop();
    } catch (e) {
      recorder.discard();
      this.onError(VOICE_FAILED);
      return;
    }
    if (discard) {
      recorder.discard();
      return;
    }
    await this.transcribe(recorder);
  }

  async transcribe(recorder: VoiceRecorder): Promise<void> {
    const audio = recorder.bytes();
    if (audio.byteLength < MIN_AUDIO_BYTES) {
      recorder.discard();
      this.onError(VOICE_EMPTY);
      return;
    }
    this.processing = true;
    try {
      const result = await postAudio(TRANSCRIBE_PATH, audio, AUDIO_TYPE);
      const text = (result.transcription ?? '').trim();
      if (text === '') {
        recorder.discard();
        this.onError(VOICE_UNHEARD);
        return;
      }
      this.onTake({ text: text, path: recorder.path });
    } catch (e) {
      recorder.discard();
      const message = (e as ApiError).message;
      this.onError(message === undefined || message === '' ? VOICE_UNHEARD : message);
    } finally {
      this.processing = false;
    }
  }

  touched(event: TouchEvent): void {
    const point = event.touches.length > 0 ? event.touches[0] : event.changedTouches[0];
    if (point === undefined) {
      return;
    }
    if (event.type === TouchType.Down) {
      this.pressedAt = Date.now();
      this.startX = point.windowX;
      this.startY = point.windowY;
      this.begin();
    } else if (event.type === TouchType.Move && !this.locked) {
      const outcome = dragOutcome(point.windowX - this.startX, point.windowY - this.startY,
        Math.min(CANCEL_MAX, this.rowWidth * CANCEL_RATIO));
      this.drag = outcome;
      if (outcome === 'lock' && this.recording) {
        this.locked = true;
      } else if (outcome === 'cancel') {
        this.released = true;
        this.finish(true);
      }
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.released = true;
      if (this.locked) {
        return;
      }
      const short = Date.now() - this.pressedAt < MIN_HOLD_MS;
      if (short && !this.processing) {
        promptAction.showToast({ message: VOICE_TOO_SHORT });
      }
      this.finish(short || event.type === TouchType.Cancel);
    }
  }

  @Builder
  orb() {
    Stack() {
      Circle()
        .width(ORB_SIZE)
        .height(ORB_SIZE)
        .fill($r('app.color.accent'))
        .opacity(0.25)
        .scale({ x: 1 + this.level * ORB_GROWTH, y: 1 + this.level * ORB_GROWTH })
        .animation({ duration: LEVEL_POLL_MS, curve: Curve.Linear })
      SymbolGlyph($r('sys.symbol.mic_fill')).fontSize(ICON_SIZE + 6).fontColor([$r('app.color.on_accent')])
        .padding(12)
        .backgroundColor($r('app.color.accent'))
        .borderRadius(ORB_SIZE)
    }
  }

  build() {
    Row({ space: 8 }) {
      if (this.recording) {
        Text(formatRecordingTime(this.elapsed)).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
        Text(this.locked ? t('Запись без рук') : (this.drag === 'cancel' ? t('Отпустите для отмены') : t('← отмена   ↑ закрепить')))
          .fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.muted'))
          .layoutWeight(1)
        if (this.locked) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(ICON_SIZE).fontColor([$r('app.color.muted')])
          }
          .width(CONTROL_HEIGHT)
          .height(CONTROL_HEIGHT)
          .backgroundColor(Color.Transparent)
          .accessibilityText(t('Отменить запись'))
          .onClick(() => this.finish(true))
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.paperplane')).fontSize(ICON_SIZE).fontColor([$r('app.color.on_accent')])
          }
          .width(CONTROL_HEIGHT)
          .height(CONTROL_HEIGHT)
          .backgroundColor($r('app.color.accent'))
          .accessibilityText(t('Закончить запись'))
          .onClick(() => this.finish(false))
        }
      }
      if (!this.locked) {
        Stack() {
          if (this.recording) {
            this.orb()
          } else if (this.processing) {
            LoadingProgress().width(CONTROL_HEIGHT - 12).height(CONTROL_HEIGHT - 12).color($r('app.color.accent_text'))
          } else {
            SymbolGlyph($r('sys.symbol.mic')).fontSize(ICON_SIZE).fontColor([$r('app.color.on_accent')])
          }
        }
        .width(CONTROL_HEIGHT)
        .height(CONTROL_HEIGHT)
        .borderRadius(CONTROL_HEIGHT / 2)
        .backgroundColor(this.recording ? Color.Transparent : $r('app.color.accent'))
        .opacity(this.disabled ? 0.4 : 1)
        .accessibilityText(this.recording ? t('Идёт запись') : (this.processing ? t('Расшифровка записи') : t('Голосовой ввод')))
        .onTouch((event: TouchEvent) => this.touched(event))
      }
    }
    .layoutWeight(this.recording ? 1 : 0)
    .onAreaChange((_: Area, area: Area) => {
      this.rowWidth = Number(area.width);
    })
  }
}

export async function playTake(path: string): Promise<void> {
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  const player = await media.createAVPlayer();
  player.on('stateChange', async (state: string) => {
    if (state === 'initialized') {
      await player.prepare();
    } else if (state === 'prepared') {
      await player.play();
    } else if (state === 'completed' || state === 'error') {
      await player.release();
      fileIo.closeSync(file);
    }
  });
  player.fdSrc = { fd: file.fd };
}

export function discardTake(path: string): void {
  try {
    fileIo.unlinkSync(path);
  } catch (e) {
  }
}
