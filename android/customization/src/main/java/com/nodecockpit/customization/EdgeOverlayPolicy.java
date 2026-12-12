package com.nodecockpit.customization;
/** Pure safety/visibility policy: no trusted-overlay flags, input-filter changes or app input monitoring. */
final class EdgeOverlayPolicy {
 private String barPackage="",taskPackage="",taskComponent="",permissionPackage="";
 private java.util.Set<String> exclusions=java.util.Collections.emptySet();
 private java.util.function.Predicate<String> game=ignored->false;
 void exclusions(java.util.Set<String> packages){exclusions=packages;}
 void games(java.util.function.Predicate<String> matcher){game=matcher;}
 private boolean suppressApp(String pkg){return pkg!=null&&!pkg.isEmpty()&&(exclusions.contains(pkg)||game.test(pkg));}
 void permissionPackage(String value){permissionPackage=value==null?"":value;}
 boolean sensitive(String pkg,String component){String p=pkg==null?"":pkg.toLowerCase(java.util.Locale.ROOT),c=component==null?"":component.toLowerCase(java.util.Locale.ROOT);
  return suppressApp(pkg)||!p.isEmpty()&&(p.equals(permissionPackage)||p.equals("com.android.permissioncontroller")||p.equals("com.google.android.permissioncontroller")||p.equals("com.android.packageinstaller")||p.equals("com.google.android.packageinstaller")||p.equals("com.android.settings"))
   ||c.contains("grantpermissions")||c.contains("reviewpermissions")||c.contains("confirmdevicecredential")||c.contains("biometricprompt");
 }
 void reset(){barPackage=taskPackage=taskComponent="";}
 void bar(String pkg){if(pkg!=null&&!pkg.isEmpty())barPackage=pkg;}
 void task(String pkg,String component){
  if(pkg==null||pkg.isEmpty())return;
  String previousTask=taskPackage;
  boolean wasSensitive=sensitive(previousTask,taskComponent);
  taskPackage=pkg;taskComponent=component;
  if(wasSensitive&&!sensitive(pkg,component)&&(!suppressApp(barPackage)||barPackage.equals(previousTask)))barPackage="";
 }
 boolean blocked(){return barPackage.isEmpty()&&taskPackage.isEmpty()||sensitive(barPackage,"")||sensitive(taskPackage,taskComponent);}
 String reason(){return sensitive(barPackage,"")||sensitive(taskPackage,taskComponent)?"suppressed foreground":barPackage.isEmpty()&&taskPackage.isEmpty()?"awaiting foreground":"clear";}
 static boolean needsModal(boolean exists,float target){return exists||target>0;}
}
