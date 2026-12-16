package cn.lokmir.doucun;

import android.content.Context;
import android.os.Build;
import java.io.*;
import java.util.regex.Pattern;

final class Droitong {
    private static final String STORE="com.zhuoyi.appstore.lite";
    private static final Pattern ENGINE=Pattern.compile("(?i)(?:^|[/.:_-])(?:isulad|anco|lxc)(?:$|[/.:_-])");
    private static final Pattern NAME=Pattern.compile(
        "(?i)(?:^|[^a-z0-9])(?:droitong|zhuoyitong|卓易通)(?:$|[^a-z0-9])");
    private static final Pattern CONTAINER=Pattern.compile(
        "(?i)(?:^|[/.:_-])zhuoyi(?:$|[/.:_-])");
    static boolean matches(String installer,String build,String group){
        return STORE.equals(installer)
            || NAME.matcher(build).find() || NAME.matcher(group).find()
            || CONTAINER.matcher(group).find();
    }
    static boolean bundledStore(boolean system,boolean container){
        return system||container;
    }
    // A sideloaded APK may have no installer. Generic Android, Huawei and
    // container identifiers are insufficient. Never persist or transmit these fields.
    @SuppressWarnings("deprecation")
    static boolean detect(Context app){
        String installer=null;
        try{
            installer=app.getPackageManager().getInstallerPackageName(app.getPackageName());
        }catch(RuntimeException ignored){}
        if(matches(installer,Build.DISPLAY+" "+Build.FINGERPRINT,""))return true;
        boolean container=false;
        try(BufferedReader reader=new BufferedReader(new FileReader("/proc/self/cgroup"))){
            for(String line;(line=reader.readLine())!=null;){
                if(matches(null,"",line))return true;
                if(ENGINE.matcher(line).find())container=true;
            }
        }catch(IOException|SecurityException ignored){}
        try{
            android.content.pm.ApplicationInfo info=app.getPackageManager().getApplicationInfo(STORE,0);
            return bundledStore((info.flags&android.content.pm.ApplicationInfo.FLAG_SYSTEM)!=0,container);
        }catch(android.content.pm.PackageManager.NameNotFoundException|RuntimeException ignored){}
        return false;
    }
    static String[] menu(boolean album){
        return album?new String[]{"分享原文件（先存相册）","分享到微信（先存相册）"}
            :new String[]{"分享原文件","分享到微信"};
    }
}
