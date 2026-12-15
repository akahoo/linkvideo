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
    // Resolve a Location without ever sending a cleartext request.
    static String redirect(String source,String location,boolean video,boolean upgraded){
        if(!allowed(source,true)||location==null||location.trim().isEmpty())return null;
        try{
            String next=new java.net.URL(new java.net.URL(source),location).toString();
            URI target=new URI(next);
            if("http".equalsIgnoreCase(target.getScheme())){
                if(!video||upgraded||target.getRawUserInfo()!=null||target.getHost()==null||
                   (target.getPort()!=-1&&target.getPort()!=80))return null;
                next="https://"+target.getHost()+target.getRawPath()+
                    (target.getRawQuery()==null?"":"?"+target.getRawQuery());
            }
            if(!allowed(next,true)||next.equals(source)||video&&watermarked(target))return null;
            return next;
        }catch(Exception bad){return null;}
    }
    static JSONArray renewedVideo(String work,String page,JSONArray old,JSONArray fresh)throws JSONException{
        JSONArray result=new JSONArray();
        if(work.isEmpty()||!allowed(page,false)||!work.equals(work(page))||old.length()!=1||fresh.length()!=1)return result;
        JSONObject before=old.getJSONObject(0),next=fresh.getJSONObject(0);
        if(!before.optBoolean("standalone")||before.optBoolean("renewed")||!next.optBoolean("standalone"))return result;
        Set<String> seen=new HashSet<>();
        JSONArray tried=before.getJSONArray("urls"),urls=videoURLs(next.getJSONArray("urls")),unused=new JSONArray();
        for(int i=0;i<tried.length();i++)seen.add(tried.getString(i));
        for(int i=0;i<urls.length();i++)if(seen.add(urls.getString(i)))unused.put(urls.getString(i));
        if(unused.length()>0)result.put(item("1v",true,unused).put("standalone",true).put("renewed",true));
        return result;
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
    static boolean watermarked(URI uri) {
        return "/aweme/v1/playwm".equalsIgnoreCase(uri.getPath())
            || "/aweme/v1/playwm/".equalsIgnoreCase(uri.getPath());
    }
    // Mirror iOS VideoDownloadPolicy. Never change a signed query or guess a different ID.
    private static String playback(URI uri) {
        if(!"aweme.snssdk.com".equalsIgnoreCase(uri.getHost()) || uri.getRawQuery()==null)return null;
        String id=null;
        try {
            for(String pair:uri.getRawQuery().split("&")){
                int eq=pair.indexOf('=');
                String key=java.net.URLDecoder.decode(eq<0?pair:pair.substring(0,eq),"UTF-8");
                if(!"video_id".equals(key))continue;
                if(id!=null || eq<0)return null;
                id=java.net.URLDecoder.decode(pair.substring(eq+1),"UTF-8");
                if(!id.matches("[a-zA-Z0-9_-]{1,128}"))return null;
            }
        }catch(Exception invalid){return null;}
        if(id==null)return null;
        String result="https://"+uri.getRawAuthority()+"/aweme/v1/play"
            +(uri.getPath().endsWith("/")?"/":"")+"?"+uri.getRawQuery();
        return allowed(result,true)?result:null;
    }
    static JSONArray videoURLs(JSONArray input){
        Set<String> normal=new LinkedHashSet<>(),fallback=new LinkedHashSet<>();
        for(int i=0;i<input.length();i++){
            String raw=input.optString(i);
            if(!allowed(raw,true))continue;
            URI uri=URI.create(raw);
            if(!watermarked(uri))normal.add(raw);
            else {
                String equivalent=playback(uri);
                if(equivalent!=null)fallback.add(equivalent);
            }
        }
        normal.addAll(fallback);
        JSONArray result=new JSONArray();
        for(String raw:normal){
            if(result.length()==12)break;
            result.put(raw);
        }
        return result;
    }
    static JSONObject item(String id,boolean video,JSONArray urls)throws JSONException{
        return new JSONObject().put("id",id).put("video",video).put("urls",video?videoURLs(urls):urls);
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
            if(slot==0 && video){
                for(int j=0;j<urls.length();j++)single.put(urls.optString(j));
                continue;
            }
            if(slot<1||slot>50)continue;
            album=true;
            tasks.put(item(slot+(video?"v":"p"),video,urls));
            JSONArray clips=new JSONArray();
            append(clips,c.optJSONArray("pairedVideoURLs"));
            if(!video && motion && clips.length()>0)tasks.put(item(slot+"m",true,clips));
        }
        if(!album && single.length()>0)tasks.put(item("1v",true,single).put("standalone",true));
        return tasks;
    }
}
