package cn.lokmir.doucun;

import org.json.*;
import java.util.*;

final class Tasks {
    // Earlier exit requires two identical, completed responses for the intended video.
    static String stableVideo(JSONObject page,JSONArray tasks,String expected){
        String url=page.optString("page");
        if(expected==null||expected.isEmpty()||!expected.equals(Parser.work(url))||!url.contains("/video/")
            ||!page.optBoolean("hasCapturedWorkResponse")||page.optBoolean("workResponsePending")
            ||page.optBoolean("hasStructuredImages")||page.optBoolean("hasStructuredAlbum")||tasks.length()!=1)return null;
        JSONObject task=tasks.optJSONObject(0);
        if(task==null||!task.optBoolean("standalone")||!task.optBoolean("video"))return null;
        JSONArray urls=task.optJSONArray("urls");
        return urls==null||urls.length()==0?null:url+"|"+urls;
    }
    static JSONArray remaining(JSONArray plan,Set<String> done){
        JSONArray left=new JSONArray();
        for(int i=0;i<plan.length();i++){
            JSONObject t=plan.optJSONObject(i);
            if(t!=null&&!done.contains(t.optString("id")))left.put(t);
        }
        return left;
    }
    static JSONArray select(JSONArray plan,String id){
        JSONArray one=new JSONArray();
        for(int i=0;i<plan.length();i++){
            JSONObject t=plan.optJSONObject(i);
            if(t!=null&&(id==null||id.equals(t.optString("id"))))one.put(t);
        }
        return one;
    }
    // Album positions 1...50 belong to source media. The optional movie is always last.
    static final String MOVIE="51v";
    static JSONObject compilation(JSONArray source,String work,String revision){
        if(!work.startsWith("xhs-"))return null;
        JSONArray slots=new JSONArray();
        for(int i=1;i<source.length();i++){
            String id=source.optJSONObject(i).optString("id");
            if(id.endsWith("m")&&source.optJSONObject(i-1).optString("id").equals(id.substring(0,id.length()-1)+"p"))
                slots.put(id);
        }
        if(slots.length()<2)return null;
        try{return new JSONObject().put("id",MOVIE).put("video",true).put("urls",new JSONArray())
                .put("slots",slots).put("edition",revision+":"+slots);}
        catch(JSONException invalid){return null;}
    }
    static String label(String id){
        if(MOVIE.equals(id))return "实况合集";
        if(id.isEmpty())return "未知项目";
        return "第 "+id.substring(0,id.length()-1)+" 项 · "+(id.endsWith("m")?"动态片段":id.endsWith("v")?"视频":"图片");
    }
    static boolean newCopy(String previous,long stamp,String link,long now){
        return link!=null&&(!link.equals(previous)||(now>0&&now!=stamp));
    }
}
