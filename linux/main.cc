#include "my_application.h"

int main(int argc, char** argv) {
  // WM_CLASSの元になるプログラム名。AppImageではargv[0]がファイル名になり、
  // .desktopのStartupWMClass=dolceと一致せず、タスクバーに標準アイコンが出るため固定する
  g_set_prgname("dolce");
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
