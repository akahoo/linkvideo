package cn.lokmir.doucun;

import android.content.*;
import android.net.Uri;
import java.util.*;
import java.text.*;
import org.json.*;

final class Store {
    final SharedPreferences p;
    final Context context;
    Store(Context context){this.context=context.getApplicationContext();p=context.getSharedPreferences("settings",0);}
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
        fail(reason,p.getString("source",""),p.getString("original",""));
    }
    void fail(String reason,String page,String original){
        if(!on("logs"))return;
        String link=Parser.logLink(page),input=Parser.logLink(original);
        if(link.isEmpty())link=input;
        String detail=link.isEmpty()?"":"\n作品链接 "+link;
        if(!input.equals(link)&&input.startsWith("https://v.douyin.com/"))detail+="\n分享短链 "+input;
        add("errors",new SimpleDateFormat("yyyy-MM-dd HH:mm:ss",Locale.CHINA).format(new Date())+"  "+reason+detail,100);
        Report.export(this);
    }
    void checkpoint(JSONArray tasks,String key,String url,String state){
        checkpoint(tasks,key,url,state,key.equals(p.getString("work",""))?p.getString("original",""):"");
    }
    void checkpoint(JSONArray tasks,String key,String url,String state,String original){
        SharedPreferences.Editor edit=p.edit();
        if(tasks.length()==0)edit.remove("todo").remove("work").remove("source").remove("state").remove("original");
        else edit.putString("todo",tasks.toString()).putString("work",key).putString("source",url)
            .putString("state",state).putString("original",Parser.logLink(original));
        edit.commit();
    }
    void clearTask(){checkpoint(new JSONArray(),"","","");}
    void record(String work,String id,Uri uri,boolean video,long duration,java.io.File copy)throws Exception{
        add("saved",work+"."+id,5000);
        synchronized(Store.class){
        if(!on("history")){if(copy!=null)copy.delete();return;}
        JSONArray old=array("recent"),next=new JSONArray(),items=new JSONArray();
        next.put(new JSONObject().put("work",work).put("items",items));
        for(int i=0;i<old.length();i++){
            JSONObject group=old.getJSONObject(i);
            if(!work.equals(group.optString("work"))){
                if(next.length()<20||hasCopy(group))next.put(group);
                continue;
            }
            JSONArray previous=group.getJSONArray("items");
            for(int j=0;j<previous.length();j++)if(!id.equals(previous.getJSONObject(j).optString("id")))items.put(previous.getJSONObject(j));
        }
        JSONObject saved=new JSONObject().put("id",id).put("uri",uri.toString()).put("video",video).put("ms",duration);
        MediaCache.attach(saved,copy,System.currentTimeMillis());
        items.put(saved);
        ArrayList<JSONObject> ordered=new ArrayList<>();
        for(int i=0;i<items.length();i++)ordered.add(items.getJSONObject(i));
        ordered.sort(Comparator.comparingInt(o->{
            String n=o.optString("id","1p");
            return Integer.parseInt(n.substring(0,n.length()-1))*2+(n.endsWith("m")?1:0);
        }));
        next.getJSONObject(0).put("items",new JSONArray(ordered));
        p.edit().putString("recent",next.toString()).apply();
        }
    }
    private static boolean hasCopy(JSONObject group)throws JSONException{
        JSONArray items=group.getJSONArray("items");
        for(int i=0;i<items.length();i++)if(items.getJSONObject(i).has("cache"))return true;
        return false;
    }
}
