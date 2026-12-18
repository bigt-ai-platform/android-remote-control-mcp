import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { getAppController } from '../app/AppController';
import { appRuntime } from '../data/AppRuntime';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    appRuntime.setContext(this.context);
    appRuntime.captureSharedWant(want);
    getAppController().init(this.context);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    appRuntime.captureSharedWant(want);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index');
  }
}
