package cn.lokmir.doucun;

import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import android.provider.MediaStore;
import android.provider.MediaStore.MediaColumns;
import java.io.*;
import java.util.*;
import org.json.*;

/** Only the original MediaStore row owned by this installation can be removed. */
final class DownloadRemoval {
    private static final String[] COLUMNS={MediaColumns._ID,MediaColumns.OWNER_PACKAGE_NAME,
        MediaColumns.RELATIVE_PATH,MediaColumns.DISPLAY_NAME,MediaColumns.SIZE,MediaColumns.DATE_MODIFIED};
    private static final String FILTER=MediaColumns.OWNER_PACKAGE_NAME+"=? AND "+
        MediaColumns.RELATIVE_PATH+"=? AND "+MediaColumns.IS_PENDING+"=0";
    static boolean eligible(String app,String owner,boolean video,String folder,String name){
        return app.equals(owner)&&name!=null&&(
            (folder(video).equals(folder)||ALBUM.equals(folder))&&name.startsWith("DouCun_")
            ||(destination(video,false).equals(folder)||ALBUM.equals(folder))&&name.startsWith("DouCunSaved_"))
            &&name.matches("DouCun(?:Saved)?_[0-9]{13}_[1-9][0-9]*\\.[a-zA-Z0-9]{1,10}");
    }
    static final String ALBUM="DCIM/DouCun/";
    static String destination(boolean video,boolean group){
        return group?ALBUM:(video?"Movies/":"Pictures/");
    }
    // Move only a still-matching owned row. Never copy or delete on a failed move.
    static void organize(MediaCache cache){
        synchronized(Store.class){
            Store db=cache.db;
            if(!db.on("groupAlbum"))return;
            try{
                ContentValues values=new ContentValues();
                values.put(MediaColumns.RELATIVE_PATH,ALBUM);
                for(Map.Entry<Uri,List<String>> row:inspect(cache).rows.entrySet()){
                    if(!db.on("groupAlbum"))return;
                    if(ALBUM.equals(row.getValue().get(1)))continue;
                    try{
                        db.context.getContentResolver().update(row.getKey(),values,MATCH,row.getValue().toArray(new String[0]));
                    }catch(Exception ignored){ /* Leave the original in place. */ }
                }
            }catch(Exception ignored){ /* Try again on next launch. */ }
        }
    }
    private static final String MATCH=FILTER+" AND "+MediaColumns.DISPLAY_NAME+"=? AND "+MediaColumns.SIZE+"=? AND "+
        MediaColumns.DATE_MODIFIED+"=?";
    private static String folder(boolean video){return (video?"Movies":"Pictures")+"/DouCun/";}
    final Map<Uri,List<String>> rows=new LinkedHashMap<>();
    final Set<String> cached=new HashSet<>();
    final String history;
    int photos,videos,appPhotos,appVideos;
    long bytes;
    private DownloadRemoval(String history){this.history=history;}

    static DownloadRemoval inspect(MediaCache cache)throws Exception{
        Store db=cache.db;
        DownloadRemoval plan=new DownloadRemoval(db.p.getString("recent","[]"));
        String app=db.context.getPackageName();
        ContentResolver resolver=db.context.getContentResolver();
        for(boolean video:new boolean[]{false,true}){
            Uri collection=video?MediaStore.Video.Media.EXTERNAL_CONTENT_URI:MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
            for(String dir:new String[]{ALBUM,folder(video),destination(video,false)})
            try(Cursor cursor=resolver.query(collection,COLUMNS,FILTER,new String[]{app,dir},null)){
                if(cursor==null)throw new IOException("无法读取相册");
                while(cursor.moveToNext()){
                    String owner=cursor.getString(1),path=cursor.getString(2),name=cursor.getString(3);
                    if(!dir.equals(path)||!eligible(app,owner,video,path,name)||cursor.isNull(4)||cursor.isNull(5))continue;
                    Uri uri=ContentUris.withAppendedId(collection,cursor.getLong(0));
                    if(plan.rows.put(uri,Arrays.asList(app,path,name,cursor.getString(4),cursor.getString(5)))==null){
                        if(video)plan.videos++;else plan.photos++;
                    }
                }
            }
        }
        JSONArray groups=new JSONArray(plan.history);
        long now=System.currentTimeMillis();
        for(int i=0;i<groups.length();i++){
            JSONArray items=groups.getJSONObject(i).getJSONArray("items");
            for(int j=0;j<items.length();j++){
                JSONObject item=items.getJSONObject(j);
                File file=cache.find(item,now);
                if(file!=null&&plan.cached.add(file.getName())){
                    if(item.optBoolean("video"))plan.appVideos++;else plan.appPhotos++;
                    plan.bytes+=file.length();
                }
            }
        }
        return plan;
    }

    Set<Uri> selection;
    String retained;
    static DownloadRemoval selected(MediaCache cache,Set<Uri> selection)throws Exception{
        if(selection.isEmpty())throw new IOException();
        DownloadRemoval plan=inspect(cache);
        plan.selection=new HashSet<>(selection);
        plan.cached.clear();
        plan.bytes=plan.appPhotos=plan.appVideos=plan.photos=plan.videos=0;
        JSONArray groups=new JSONArray(plan.history),keep=new JSONArray();
        Set<Uri> found=new HashSet<>();
        Set<String> protectedFiles=new HashSet<>();
        Map<Uri,List<String>> matches=new LinkedHashMap<>();
        ContentResolver resolver=cache.db.context.getContentResolver();
        for(int i=0;i<groups.length();i++){
            JSONObject group=groups.getJSONObject(i);
            JSONArray items=group.getJSONArray("items"),rest=new JSONArray();
            for(int j=0;j<items.length();j++){
                JSONObject item=items.getJSONObject(j);
                Uri key=Uri.parse(item.getString("uri"));
                if(!selection.contains(key)){
                    rest.put(item);
                    protectedFiles.add(item.optString("cache"));
                    continue;
                }
                if(!found.add(key))throw new IOException();
                boolean video=item.optBoolean("video");
                File file=cache.find(item,System.currentTimeMillis());
                if(file!=null&&plan.cached.add(file.getName())){
                    if(video)plan.appVideos++;else plan.appPhotos++;
                    plan.bytes+=file.length();
                }
                byte[] hash=null;
                Uri matched=null;
                for(Map.Entry<Uri,List<String>> row:plan.rows.entrySet()){
                    Uri uri=row.getKey();
                    if(video!=uri.getPathSegments().contains("video"))continue;
                    if(!uri.equals(key)){
                        if(file==null||!String.valueOf(file.length()).equals(row.getValue().get(3)))continue;
                        if(hash==null)hash=MediaCache.digest(new FileInputStream(file));
                        if(!Arrays.equals(hash,MediaCache.digest(resolver.openInputStream(uri))))continue;
                    }
                    if(matched!=null){matched=null;break;}
                    matched=uri;
                }
                if(matched!=null&&matches.put(matched,plan.rows.get(matched))==null){
                    if(video)plan.videos++;else plan.photos++;
                }
            }
            if(rest.length()>0)keep.put(group.put("items",rest));
        }
        if(!found.equals(selection)||!Collections.disjoint(protectedFiles,plan.cached))throw new IOException();
        plan.retained=keep.toString();
        plan.rows.clear();plan.rows.putAll(matches);
        return plan;
    }
    boolean empty(){return rows.isEmpty()&&"[]".equals(history);}
    String counts(){
        return "手机相册中由 DouCun 保存的照片 "+photos+" 张、视频 "+videos+" 个。\n"
            +"App 缓存中有照片 "+appPhotos+" 张、视频 "+appVideos+" 个。";
    }
    String remove(MediaCache cache){
        int removed=0;
        synchronized(Store.class){
            try{
                DownloadRemoval current=selection==null?inspect(cache):selected(cache,selection);
                if(!rows.equals(current.rows)||!history.equals(current.history)||!cached.equals(current.cached)||Transfer.busy)
                    return "下载内容有变化，请重新核对。未执行删除。";
                // Match the snapshot again in the delete itself, including ownership and modification time.
                for(Map.Entry<Uri,List<String>> row:rows.entrySet()){
                    int count=cache.db.context.getContentResolver().delete(row.getKey(),
                        MATCH,row.getValue().toArray(new String[0]));
                    if(count!=1)throw new IOException();
                    removed++;
                }
            }catch(Exception failed){
                cache.db.fail("删除相册内容未完成 · "+failed.getClass().getSimpleName()+" · 已删除 "+removed+"/"+rows.size(),"","");
                return "手机相册已删除 "+removed+" 项，其余未完成。App 缓存已保留，请检查权限后重试。";
            }
            if(selection!=null){
                String summary="手机相册已删除照片 "+photos+" 张、视频 "+videos+" 个。";
                if(!cache.db.p.edit().putString("recent",retained).commit())return summary+"最近保存记录更新失败。";
                boolean ok=true;
                for(String name:cached){
                    File file=new File(cache.root,name);
                    if(file.exists()&&!file.delete())ok=false;
                }
                return summary+(ok?"已清除选中项的缓存和记录。":"部分缓存清理失败。");
            }
            long left=cache.sweep(true,true,System.currentTimeMillis());
            return "手机相册已删除照片 "+photos+" 张、视频 "+videos+" 个。"
                +(left==0?"已清除 App 缓存和最近保存记录。":"部分缓存未清除，请重试。");
        }
    }
}
