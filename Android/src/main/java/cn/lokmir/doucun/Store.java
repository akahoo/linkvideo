package cn.lokmir.doucun;

import android.content.*;
import android.net.Uri;
import java.util.*;
import java.text.*;
import org.json.*;

final class Store {
    final SharedPreferences p;
    Store(Context context){p=context.getSharedPreferences("settings",0);}
    boolean on(String key){return p.getBoolean(key,true);}
    JSONArray array(String key){
        try{return new JSONArray(p.getString(key,"[]"));}catch(Exception e){return new JSONArray();}
    }
    void add(String key,Object value,int max) {
        JSONArray old=array(key),next=new JSONArray().put(value);
        for(int i=0;i<old.length() && next.length()<max;i++)
            if(!value.equals(old.opt(i)))next.put(old.opt(i));
        p.edit().putString(key,next.toString()).apply();
    }
    void fail(String reason){
        if(on("logs"))add("errors",new SimpleDateFormat("yyyy-MM-dd HH:mm:ss",Locale.CHINA).format(new Date())+"  "+reason,100);
    }
    void record(String work,String id,Uri uri,boolean video,long duration)throws Exception{
        add("saved",work+"."+id,5000);
        if(!on("history"))return;
        JSONArray old=array("recent"),next=new JSONArray(),items=new JSONArray();
        next.put(new JSONObject().put("work",work).put("items",items));
        for(int i=0;i<old.length();i++){
            JSONObject group=old.getJSONObject(i);
            if(!work.equals(group.optString("work"))){
                if(next.length()<20)next.put(group);
                continue;
            }
            JSONArray previous=group.getJSONArray("items");
            for(int j=0;j<previous.length();j++)if(!id.equals(previous.getJSONObject(j).optString("id")))items.put(previous.getJSONObject(j));
        }
        items.put(new JSONObject().put("id",id).put("uri",uri.toString()).put("video",video).put("ms",duration));
        p.edit().putString("recent",next.toString()).apply();
    }
}
