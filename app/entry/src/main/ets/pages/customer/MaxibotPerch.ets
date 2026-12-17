import { MaxibotFace, NEUTRAL_FACE } from './MaxibotFace';
import { t } from '../../core/I18n';

const PERCH_SIZE = 44;
const SLEEP_AFTER_MS = 5000;
const IDLE_POLL_MS = 500;
const BLINK_MIN_MS = 2400;
const BLINK_MAX_MS = 5600;
const BLINK_HOLD_MS = 140;
const BOB_RISE = 2.4;
const BOB_PERIOD_MS = 2700;
const RAGE_CLICKS = 3;
const RAGE_WINDOW_MS = 2 * 60 * 1000;
const DELIGHT_MS = 1600;
const RAGE_MS = 5500;
const SHAKE_STEP_MS = 60;
const SHAKE_OFFSET = 4;
const SHAKE_STEPS = 12;
const FLOAT_RISE = 28;
const HEARTS = ['♥', '♥', '♥'];
const SNORES = ['z', 'z', 'Z'];

export function recordMaxibotClick(clicks: number[], now: number): number[] {
  return clicks.filter((clickedAt: number) => now >= clickedAt && now - clickedAt <= RAGE_WINDOW_MS).concat([now]);
}

@Component
export struct MaxibotPerch {
  @Prop busy: boolean = false;
  @Prop @Watch('woke') activity: number = 0;
  @State face: string = NEUTRAL_FACE;
  @State reaction: string = '';
  @State asleep: boolean = false;
  @State bob: number = 0;
  @State lift: number = 0;
  @State shake: number = 0;
  @State bounce: number = 1;
  @State floatUp: number = 0;
  @State floatOpacity: number = 0;
  @State auraScale: number = 1;
  private lastActivity: number = Date.now();
  private clicks: number[] = [];
  private idleTimer: number = -1;
  private blinkTimer: number = -1;
  private reactionTimer: number = -1;
  private floatTimer: number = -1;

  aboutToAppear(): void {
    this.idleTimer = setInterval(() => this.checkIdle(), IDLE_POLL_MS);
    this.scheduleBlink();
    this.getUIContext().animateTo({ duration: BOB_PERIOD_MS, curve: Curve.EaseInOut, iterations: -1,
      playMode: PlayMode.Alternate }, () => {
      this.bob = -BOB_RISE;
    });
  }

  aboutToDisappear(): void {
    clearInterval(this.idleTimer);
    clearTimeout(this.blinkTimer);
    clearTimeout(this.reactionTimer);
    clearInterval(this.floatTimer);
  }

  woke(): void {
    this.lastActivity = Date.now();
    if (this.asleep) {
      this.asleep = false;
      this.face = NEUTRAL_FACE;
      this.stopFloat();
    }
  }

  checkIdle(): void {
    if (this.busy || this.reaction !== '') {
      this.lastActivity = Date.now();
      if (this.asleep) {
        this.woke();
      }
      return;
    }
    if (!this.asleep && Date.now() - this.lastActivity >= SLEEP_AFTER_MS) {
      this.asleep = true;
      this.face = 'calm';
      this.startFloat();
    }
  }

  scheduleBlink(): void {
    this.blinkTimer = setTimeout(() => {
      if (!this.asleep && this.reaction === '') {
        this.face = 'blink';
        setTimeout(() => {
          if (!this.asleep && this.reaction === '') {
            this.face = NEUTRAL_FACE;
          }
        }, BLINK_HOLD_MS);
      }
      this.scheduleBlink();
    }, BLINK_MIN_MS + Math.random() * (BLINK_MAX_MS - BLINK_MIN_MS));
  }

  startFloat(): void {
    const rise = (): void => {
      this.floatUp = 0;
      this.floatOpacity = 1;
      this.getUIContext().animateTo({ duration: DELIGHT_MS, curve: Curve.EaseOut }, () => {
        this.floatUp = -FLOAT_RISE;
        this.floatOpacity = 0;
      });
    };
    rise();
    clearInterval(this.floatTimer);
    this.floatTimer = setInterval(rise, DELIGHT_MS + BLINK_HOLD_MS);
  }

  stopFloat(): void {
    clearInterval(this.floatTimer);
    this.floatOpacity = 0;
  }

  finish(): void {
    clearTimeout(this.reactionTimer);
    this.stopFloat();
    this.reaction = '';
    this.face = NEUTRAL_FACE;
    this.shake = 0;
    this.bounce = 1;
    this.auraScale = 1;
    this.lastActivity = Date.now();
  }

  delight(): void {
    this.reaction = 'delight';
    this.face = 'blink';
    this.getUIContext().keyframeAnimateTo({ iterations: 1 }, [
      { duration: 180, curve: Curve.EaseOut, event: () => {
        this.bounce = 1.18;
        this.lift = -6;
      } },
      { duration: 260, curve: Curve.EaseIn, event: () => {
        this.bounce = 0.94;
        this.lift = 0;
      } },
      { duration: 220, curve: Curve.EaseOut, event: () => {
        this.bounce = 1;
      } }
    ]);
    this.startFloat();
    this.reactionTimer = setTimeout(() => this.finish(), DELIGHT_MS);
  }

  rage(): void {
    this.reaction = 'rage';
    this.face = 'narrowed';
    this.stopFloat();
    const frames: KeyframeState[] = [];
    for (let i = 0; i < SHAKE_STEPS; i++) {
      frames.push({ duration: SHAKE_STEP_MS, curve: Curve.Linear, event: () => {
        this.shake = i % 2 === 0 ? SHAKE_OFFSET : -SHAKE_OFFSET;
      } });
    }
    frames.push({ duration: SHAKE_STEP_MS, curve: Curve.Linear, event: () => {
      this.shake = 0;
    } });
    this.getUIContext().keyframeAnimateTo({ iterations: 1 }, frames);
    this.getUIContext().animateTo({ duration: 700, curve: Curve.EaseInOut, iterations: 6, playMode: PlayMode.Alternate }, () => {
      this.auraScale = 1.45;
    });
    this.reactionTimer = setTimeout(() => this.finish(), RAGE_MS);
  }

  poke(): void {
    if (this.reaction === 'rage') {
      return;
    }
    this.woke();
    this.clicks = recordMaxibotClick(this.clicks, Date.now());
    if (this.clicks.length >= RAGE_CLICKS) {
      this.clicks = [];
      clearTimeout(this.reactionTimer);
      this.rage();
      return;
    }
    if (this.reaction === '') {
      this.delight();
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.reaction === 'rage') {
        Circle()
          .width(PERCH_SIZE)
          .height(PERCH_SIZE)
          .fill($r('app.color.danger_wash'))
          .scale({ x: this.auraScale, y: this.auraScale })
      }
      MaxibotFace({ face: this.face, faceSize: PERCH_SIZE })
        .translate({ x: this.shake, y: this.bob + this.lift })
        .scale({ x: this.bounce, y: this.bounce })
      Row({ space: 4 }) {
        ForEach(this.reaction === 'delight' ? HEARTS : SNORES, (mark: string, index: number) => {
          Text(mark)
            .fontSize(this.reaction === 'delight' ? 12 : 10 + index * 3)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.reaction === 'delight' ? $r('app.color.danger_text') : $r('app.color.muted'))
            .translate({ y: this.floatUp * (1 + index * 0.3) })
        }, (mark: string, index: number) => `${this.reaction}-${index}`)
      }
      .opacity(this.floatOpacity)
      .position({ x: PERCH_SIZE * 0.55, y: -PERCH_SIZE * 0.2 })
    }
    .width(PERCH_SIZE)
    .height(PERCH_SIZE)
    .accessibilityText(t('Анимировать Maxibot'))
    .onClick(() => this.poke())
  }
}
