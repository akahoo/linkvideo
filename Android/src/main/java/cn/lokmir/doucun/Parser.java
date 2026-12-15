package cn.lokmir.doucun;

import java.net.URI;
import java.util.*;
import java.util.regex.*;
import org.json.*;

final class Parser {
    static final Pattern URL = Pattern.compile("https?://[^\\s<>\"'，。；！、（）【】]+", Pattern.CASE_INSENSITIVE);
    static final Pattern WORK = Pattern.compile("(?:/(?:video|note|slides)/|[?&]modal_id=)(\\d{10,})");
    static String work(String url) {
        Matcher m=WORK.matcher(url);
        return m.find()?m.group(1):"";
    }
    static boolean allowed(String raw,boolean media) {
        try {
            if(raw.length()>16384 || raw.contains("\\")) return false;
            URI uri=new URI(raw);
            if(!"https".equalsIgnoreCase(uri.getScheme()) || uri.getRawUserInfo()!=null ||
                (uri.getPort()!=-1 && uri.getPort()!=443)) return false;
            String host=uri.getHost().toLowerCase(Locale.ROOT);
            String domains="douyin.com iesdouyin.com";
            if(media) domains+=" douyinvod.com bytecdn.com ibytedtos.com ixigua.com snssdk.com amemv.com pstatp.com toutiaovod.com volccdn.com bytedance.com zcidclink.com 365yg.com douyinpic.com douyincdn.com byteimg.com";
            for(String d:domains.split(" ")) if(host.equals(d)||host.endsWith("."+d))return true;
        } catch(Exception ignored){}
        return false;
    }
    static String link(String text){
        if(text==null || text.length()>65536)return null;
        Matcher m=URL.matcher(text);
        String result=null;
        while(m.find()){
            String url=m.group().replaceFirst("(?i)^http:","https:").replaceFirst("[.,!;)]+$","");
            if(!allowed(url,false))continue;
            if(result!=null&&!result.equals(url))return null;
            result=url;
        }
        return result;
    }
    static void append(JSONArray list,JSONArray src) {
        if(src==null)return;
        for(int i=0;i<src.length() && list.length()<12;i++)
            if(allowed(src.optString(i),true))list.put(src.optString(i));
    }
    static JSONObject item(String id,boolean video,JSONArray urls)throws JSONException{
        return new JSONObject().put("id",id).put("video",video).put("urls",urls);
    }
    static JSONArray plan(JSONObject result,boolean motion)throws JSONException{
        JSONArray entries=result.getJSONArray("candidates"),tasks=new JSONArray(),single=new JSONArray();
        boolean album=result.optBoolean("hasStructuredAlbum");
        for(int i=0;i<Math.min(60,entries.length());i++){
            JSONObject c=entries.getJSONObject(i);
            boolean video=c.optString("kind").equals("video");
            int slot=c.optInt(video?"albumIndex":"imageIndex",0);
            JSONArray urls=new JSONArray();
            append(urls,new JSONArray().put(c.optString("url")));
            append(urls,c.optJSONArray("alternativeURLs"));
            if(slot==0 && video){append(single,urls);continue;}
            if(slot<1||slot>50)continue;
            album=true;
            tasks.put(item(slot+(video?"v":"p"),video,urls));
            JSONArray clips=new JSONArray();
            append(clips,c.optJSONArray("pairedVideoURLs"));
            if(!video && motion && clips.length()>0)tasks.put(item(slot+"m",true,clips));
        }
        if(!album && single.length()>0)tasks.put(item("1v",true,single));
        return tasks;
    }
}
