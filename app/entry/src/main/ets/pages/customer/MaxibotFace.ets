const VIEW_ORIGIN = 9;
const VIEW_SPAN = 82;
const BODY_CENTRE = 50;
const BODY_RADIUS = 40.7;
const FNV_OFFSET = 0x811c9dc5;
const FNV_PRIME = 0x01000193;
const SECOND_DRAW_SHIFT = 11;

export interface MaxibotEye {
  cx: number;
  cy: number;
  width: number;
  height: number;
  angle: number;
}

export interface MaxibotFacePose {
  id: string;
  eyes: MaxibotEye[];
}

export const MAXIBOT_FACES: MaxibotFacePose[] = [
  { id: 'neutral', eyes: [{ cx: 36.77, cy: 54.59, width: 19.54, height: 20.7, angle: 0 },
    { cx: 64.26, cy: 54.15, width: 19.44, height: 20.6, angle: 0 }] },
  { id: 'blink', eyes: [{ cx: 37.87, cy: 67.75, width: 5.46, height: 21.25, angle: -83.9 },
    { cx: 64.26, cy: 67.12, width: 5.3, height: 20.99, angle: 80.7 }] },
  { id: 'calm', eyes: [{ cx: 40.68, cy: 40.2, width: 5.79, height: 21.65, angle: -85.4 },
    { cx: 66.7, cy: 44.03, width: 5.73, height: 20.46, angle: -77.4 }] },
  { id: 'narrowed', eyes: [{ cx: 41.98, cy: 64.31, width: 8.6, height: 20.74, angle: -16 },
    { cx: 64.21, cy: 58.52, width: 8.57, height: 20.82, angle: -13.3 }] },
  { id: 'wink', eyes: [{ cx: 39.18, cy: 65.61, width: 8.62, height: 21.48, angle: -15.4 },
    { cx: 60.96, cy: 61.33, width: 4.71, height: 19.66, angle: 72.6 }] },
  { id: 'glance-right', eyes: [{ cx: 52.43, cy: 53.15, width: 7.78, height: 17.57, angle: 10.3 },
    { cx: 71.36, cy: 47.12, width: 6.68, height: 16.62, angle: -32.2 }] },
  { id: 'glance-up', eyes: [{ cx: 57.87, cy: 33.42, width: 8.44, height: 15.97, angle: -22 },
    { cx: 75.24, cy: 30.27, width: 5.34, height: 15.41, angle: -26.5 }] },
  { id: 'glance-left', eyes: [{ cx: 23.99, cy: 57.62, width: 5.61, height: 18.88, angle: -17.1 },
    { cx: 43.82, cy: 61.5, width: 7.96, height: 18.6, angle: 32.5 }] }
];

export const NEUTRAL_FACE = 'neutral';

export function facePose(id: string): MaxibotFacePose {
  return MAXIBOT_FACES.find((face: MaxibotFacePose) => face.id === id) ?? MAXIBOT_FACES[0];
}

function fnv1a(seed: string): number {
  let h = FNV_OFFSET;
  for (let i = 0; i < seed.length; i++) {
    h ^= seed.charCodeAt(i);
    h = Math.imul(h, FNV_PRIME);
  }
  return h >>> 0;
}

export function faceForSeed(seed: string, avoidId: string = ''): string {
  const total = MAXIBOT_FACES.length;
  const h = fnv1a(seed);
  let index = h % total;
  if (MAXIBOT_FACES[index].id === avoidId) {
    index = (index + 1 + ((h >>> SECOND_DRAW_SHIFT) % (total - 1))) % total;
  }
  return MAXIBOT_FACES[index].id;
}

@Component
export struct MaxibotFace {
  @Prop face: string = NEUTRAL_FACE;
  @Prop faceSize: number = 28;

  units(value: number): number {
    return value * this.faceSize / VIEW_SPAN;
  }

  build() {
    Stack() {
      Circle()
        .width(this.units(BODY_RADIUS * 2))
        .height(this.units(BODY_RADIUS * 2))
        .fill($r('app.color.maxibot_body'))
        .position({ x: this.units(BODY_CENTRE - BODY_RADIUS - VIEW_ORIGIN), y: this.units(BODY_CENTRE - BODY_RADIUS - VIEW_ORIGIN) })
      ForEach(facePose(this.face).eyes, (eye: MaxibotEye) => {
        Rect()
          .width(this.units(eye.width))
          .height(this.units(eye.height))
          .radius(this.units(eye.width / 2))
          .fill($r('app.color.maxibot_eyes'))
          .position({ x: this.units(eye.cx - eye.width / 2 - VIEW_ORIGIN), y: this.units(eye.cy - eye.height / 2 - VIEW_ORIGIN) })
          .rotate({ angle: eye.angle, centerX: '50%', centerY: '50%' })
          .animation({ duration: 160, curve: Curve.EaseOut })
      }, (eye: MaxibotEye, index: number) => `${index}`)
    }
    .width(this.faceSize)
    .height(this.faceSize)
    .accessibilityLevel('no')
  }
}
