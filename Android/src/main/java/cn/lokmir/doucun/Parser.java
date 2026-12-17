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
    private static URI https(String raw) {
        try {
            if(raw.length()>16384 || raw.contains("\\")) return null;
            URI uri=new URI(raw);
            if(!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost()==null || uri.getRawUserInfo()!=null ||
                (uri.getPort()!=-1 && uri.getPort()!=443)) return null;
            return uri;
        } catch(Exception invalid){return null;}
    }
    static boolean allowed(String raw,boolean media) {
        URI uri=https(raw);
        if(uri==null)return false;
        String host=uri.getHost().toLowerCase(Locale.ROOT);
        String domains="douyin.com iesdouyin.com";
        if(media) domains+=" douyinvod.com bytecdn.com ibytedtos.com ixigua.com snssdk.com amemv.com pstatp.com toutiaovod.com volccdn.com bytedance.com zcidclink.com 365yg.com douyinpic.com douyincdn.com byteimg.com";
        for(String d:domains.split(" ")) if(host.equals(d)||host.endsWith("."+d))return true;
        return false;
    }
    // Rebuild the diagnostic link from public identifiers only.
    static String logLink(String raw){
        if(!allowed(raw,false))return "";
        URI uri=URI.create(raw);
        String path=uri.getRawPath();
        if("v.douyin.com".equalsIgnoreCase(uri.getHost())&&path.matches("/[A-Za-z0-9_-]{1,128}/?"))
            return "https://v.douyin.com"+path;
        Matcher match=Pattern.compile("/(?:share/)?(note|video|slides)/([0-9]{10,32})/?").matcher(path);
        boolean identified=match.matches();
        String id=identified?match.group(2):"",kind=identified?match.group(1):"video";
        if(uri.getRawQuery()!=null)for(String query:uri.getRawQuery().split("&")){
            if(!query.startsWith("modal_id="))continue;
            String modal=query.substring(9);
            if(!modal.matches("[0-9]{10,32}")||!id.isEmpty()&&!id.equals(modal))return "";
            id=modal;
        }
        return id.isEmpty()?"":"https://www.douyin.com/"+kind+"/"+id;
    }
    private static final String DELIVERY="down-updatekh18.hbtl.cn";
    // Delivery nodes are never initial media URLs.
    private static boolean redirectEndpoint(String raw,boolean video){
        if(allowed(raw,true))return true;
        if(!video)return false;
        URI uri=https(raw);
        if(uri==null)return false;
        String host=uri.getHost().toLowerCase(Locale.ROOT);
        if(host.equals(DELIVERY))return uri.getRawPath().length()>1;
        if(!host.endsWith(".vegslb.com")&&!host.endsWith(".bdcgslb.com"))return false;
        try{
            URI asset=URI.create("https:/"+uri.getRawPath());
            String origin=asset.getHost();
            if(origin==null||!origin.equals(asset.getRawAuthority())||
                !origin.toLowerCase(Locale.ROOT).endsWith(".douyinvod.com")||
                asset.getRawPath().length()<2||watermarked(asset))return false;
            if(uri.getRawQuery()==null)return true;
            boolean seen=false;
            for(String pair:uri.getRawQuery().split("&")){
                int eq=pair.indexOf('=');
                String key=java.net.URLDecoder.decode(eq<0?pair:pair.substring(0,eq),"UTF-8");
                if(!"real_host".equals(key))continue;
                if(seen||eq<0)return false;
                seen=true;
                String value=java.net.URLDecoder.decode(pair.substring(eq+1),"UTF-8");
                if(!origin.equalsIgnoreCase(value) &&
                    !origin.equalsIgnoreCase(new String(Base64.getDecoder().decode(value),"US-ASCII")))return false;
            }
            return true;
        }catch(Exception invalid){return false;}
    }
    // Resolve a Location without ever sending a cleartext request.
    static String redirect(String source,String location,boolean video,boolean upgraded){
        if(!redirectEndpoint(source,video)||location==null||location.trim().isEmpty())return null;
        try{
            String next=new java.net.URL(new java.net.URL(source),location).toString();
            URI target=new URI(next);
            if("http".equalsIgnoreCase(target.getScheme())){
                if(!video||upgraded||target.getRawUserInfo()!=null||target.getHost()==null||
                   (target.getPort()!=-1&&target.getPort()!=80))return null;
                next="https://"+target.getHost()+target.getRawPath()+
                    (target.getRawQuery()==null?"":"?"+target.getRawQuery());
            }
            if(!redirectEndpoint(next,video)||next.equals(source)||video&&watermarked(target))return null;
            if(DELIVERY.equalsIgnoreCase(target.getHost())&&
                (!"https".equalsIgnoreCase(target.getScheme())||
                 !URI.create(source).getHost().toLowerCase(Locale.ROOT).endsWith(".douyinvod.com")))return null;
            return next;
        }catch(Exception bad){return null;}
    }
    // Input is the ordered, validated and deduplicated playback list.
    static JSONArray attempts(JSONArray urls,int used)throws JSONException{
        JSONArray plan=new JSONArray();
        for(int i=0;urls.length()>0&&i<3-used;i++)plan.put(urls.getString(i%urls.length()));
        return plan;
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
        // The same official playback entry can issue a fresh signed CDN route.
        // Only retry a re-confirmed entry, never an unchanged direct media URL.
        if(unused.length()==0)for(int i=0;i<urls.length();i++){
            String raw=urls.getString(i);
            URI uri=URI.create(raw);
            if(("/aweme/v1/play/".equals(uri.getRawPath())||"/aweme/v1/play".equals(uri.getRawPath()))
                    &&raw.equals(playback(uri))){
                unused.put(raw);break;
            }
        }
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
