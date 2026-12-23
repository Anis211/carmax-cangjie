import { i18n } from '@kit.LocalizationKit';
import { ZH } from './ZhText';

const RUSSIAN = 'ru';
const CHINESE_UI: boolean = !i18n.System.getSystemLanguage().startsWith(RUSSIAN);

export function t(text: string, ...values: (Object | null | undefined)[]): string {
  let shown = CHINESE_UI ? (ZH[text] ?? text) : text;
  values.forEach((value: Object | null | undefined, index: number) => {
    shown = shown.split(`{${index}}`).join(`${value}`);
  });
  return shown;
}

export function uiLanguage(): string {
  return CHINESE_UI ? 'zh' : RUSSIAN;
}
